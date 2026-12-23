-- Arquipélago · esquema para o Supabase (corre tudo no SQL Editor)
-- Guarda tudo numa tabela "docs" (caminho -> JSON), igual à base de dados que o jogo já usa.

create table if not exists public.docs(
  path text primary key,
  parent text not null,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create index if not exists docs_parent_idx on public.docs(parent);
create table if not exists public.leases(path text primary key, holder text not null, expires timestamptz not null);
create table if not exists public.reports(room text, uid uuid, winner text, primary key(room,uid));
create table if not exists public.finals(room text primary key, at timestamptz not null default now());
create table if not exists public.pen(room text, nick text, primary key(room,nick));
alter table public.docs enable row level security;
alter table public.leases enable row level security;
alter table public.reports enable row level security;
alter table public.finals enable row level security;
alter table public.pen enable row level security;

-- o "parent" calcula-se sempre no servidor; o caminho nunca muda
create or replace function public.docs_guard() returns trigger language plpgsql as $$
begin
  if tg_op='UPDATE' and new.path<>old.path then raise exception 'path imutavel'; end if;
  new.parent := regexp_replace(new.path,'/[^/]*$','');
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists docs_guard on public.docs;
create trigger docs_guard before insert or update on public.docs for each row execute function public.docs_guard();

-- utilizador convidado (login anonimo)?
create or replace function public.is_anon() returns boolean language sql stable as $$
  select coalesce((auth.jwt()->>'is_anonymous')::boolean,false) $$;
-- sala ranked? (os convidados nao podem sentar-se)
create or replace function public.ranked_block(p_room text) returns boolean language sql stable security definer set search_path=public as $$
  select coalesce((select data->>'mode' from docs where path='rooms/'||p_room),'')='ranked' and public.is_anon() $$;

-- lugar do utilizador numa sala (ou null)
create or replace function public.my_seat(p_room text) returns int language sql stable security definer set search_path=public as $$
  select nullif(split_part(path,'/',4),'')::int from docs
  where parent='rooms/'||p_room||'/seats' and data->>'uid'=auth.uid()::text limit 1 $$;

create or replace function public.can_insert(p text, d jsonb) returns boolean language plpgsql stable security definer set search_path=public as $$
declare a text[]:=string_to_array(p,'/'); n int:=array_length(string_to_array(p,'/'),1); me text:=auth.uid()::text; act jsonb;
begin
  if me is null then return false; end if;
  if a[1]='nicks' and n=2 then return d->>'uid'=me and a[2]=lower(d->>'nick') and a[2] ~ '^[a-z0-9_-]{3,16}$';
  elsif a[1]='profiles' and n=2 then return a[2]=me;
  elsif a[1]='rooms' and n=2 then return a[2] ~ '^[A-Z0-9]{4}$' and d->>'sdice'='1';
  elsif a[1]='rooms' and n=4 and a[3]='seats' then return d->>'uid'=me and a[4] ~ '^[0-5]$' and not ranked_block(a[2]);
  elsif a[1]='rooms' and n=4 and a[3]='moves' then
    if not (a[4] ~ '^[0-9]{5}$' and my_seat(a[2]) is not null and (d->>'p')::int=my_seat(a[2])) then return false; end if;
    act:=(d->>'a')::jsonb;
    if act->>'k'='roll' then  -- o lancamento tem de ser o que o servidor sorteou
      return exists(select 1 from docs where path='rooms/'||a[2]||'/dice/'||(act->>'r') and data->'d'=act->'d');
    end if;
    return true;
  elsif a[1]='rooms' and n=4 and a[3]='presence' then return my_seat(a[2]) is not null and a[4]=my_seat(a[2])::text;
  elsif a[1]='rooms' and n=4 and a[3]='emotes' then return my_seat(a[2]) is not null and (d->>'s')::int=my_seat(a[2]);
  elsif a[1]='queue' and n=2 then return true;
  end if;
  return false;
end $$;

create or replace function public.can_upd_old(p text, o jsonb) returns boolean language plpgsql stable security definer set search_path=public as $$
declare a text[]:=string_to_array(p,'/'); n int:=array_length(string_to_array(p,'/'),1); me text:=auth.uid()::text;
begin
  if me is null then return false; end if;
  if a[1]='nicks' and n=2 then return o->>'uid'=me;
  elsif a[1]='profiles' and n=2 then return a[2]=me;
  elsif a[1]='rooms' and n=2 then return my_seat(a[2]) is not null;
  elsif a[1]='rooms' and n=4 and a[3]='seats' then return o->>'uid'=me or coalesce((o->>'t')::numeric,0) < extract(epoch from now())*1000-600000;
  elsif a[1]='rooms' and n=4 and a[3]='presence' then return a[4]=my_seat(a[2])::text;
  elsif a[1]='queue' and n=2 then return true;
  end if;
  return false;
end $$;

create or replace function public.can_upd_new(p text, d jsonb) returns boolean language plpgsql stable security definer set search_path=public as $$
declare a text[]:=string_to_array(p,'/'); n int:=array_length(string_to_array(p,'/'),1); me text:=auth.uid()::text;
begin
  if me is null then return false; end if;
  if a[1]='nicks' and n=2 then return d->>'uid'=me and a[2]=lower(d->>'nick');
  elsif a[1]='rooms' and n=2 then return my_seat(a[2]) is not null;
  elsif a[1]='rooms' and n=4 and a[3]='seats' then return d->>'uid'=me and not ranked_block(a[2]);
  elsif a[1]='profiles' and n=2 then return a[2]=me;
  elsif a[1]='rooms' and n=4 and a[3]='presence' then return a[4]=my_seat(a[2])::text;
  elsif a[1]='queue' and n=2 then return true;
  end if;
  return false;
end $$;

create or replace function public.can_delete(p text, o jsonb) returns boolean language plpgsql stable security definer set search_path=public as $$
declare a text[]:=string_to_array(p,'/'); n int:=array_length(string_to_array(p,'/'),1); me text:=auth.uid()::text;
begin
  if me is null then return false; end if;
  if a[1]='nicks' and n=2 then return o->>'uid'=me;
  elsif a[1]='rooms' and n=4 and a[3]='seats' then return o->>'uid'=me;
  end if;
  return false;
end $$;

drop policy if exists docs_select on public.docs;
drop policy if exists docs_insert on public.docs;
drop policy if exists docs_update on public.docs;
drop policy if exists docs_delete on public.docs;
create policy docs_select on public.docs for select to authenticated using (true);
create policy docs_insert on public.docs for insert to authenticated with check (public.can_insert(path,data));
create policy docs_update on public.docs for update to authenticated using (public.can_upd_old(path,data)) with check (public.can_upd_new(path,data));
create policy docs_delete on public.docs for delete to authenticated using (public.can_delete(path,data));

-- junta campos a um documento existente (devolve quantas linhas mudaram)
create or replace function public.doc_merge(p_path text, p_patch jsonb) returns int language sql security invoker as $$
  with u as (update public.docs set data=data||p_patch where path=p_path returning 1) select count(*)::int from u $$;

-- "reserva" curta de um caminho (evita corridas)
create or replace function public.doc_acquire(p_path text, p_holder text, p_ttl int) returns boolean language plpgsql security definer set search_path=public as $$
declare ok boolean;
begin
  if auth.uid() is null or p_holder<>auth.uid()::text then return false; end if;
  insert into leases(path,holder,expires) values(p_path,p_holder,now()+make_interval(secs=>greatest(p_ttl,1000)/1000.0))
  on conflict(path) do update set holder=excluded.holder, expires=excluded.expires
  where leases.expires<now() or leases.holder=excluded.holder
  returning true into ok;
  return coalesce(ok,false);
end $$;

-- ranking: so o servidor escreve. Ranked conta quando a maioria dos jogadores reais indica o mesmo vencedor
create or replace function public.report_result(p_room text, p_winner text) returns void language plpgsql security definer set search_path=public as $$
declare r jsonb; hs jsonb; humans int; cnt int; h jsonb; nk text; old jsonb; won boolean;
begin
  if auth.uid() is null then return; end if;
  select data into r from docs where path='rooms/'||p_room;
  if r is null or r->>'mode'<>'ranked' or r->>'humans' is null then return; end if;
  hs:=(r->>'humans')::jsonb; humans:=jsonb_array_length(hs);
  if humans<(r->>'np')::int then return; end if;
  if my_seat(p_room) is null or exists(select 1 from finals where room=p_room) then return; end if;
  insert into reports(room,uid,winner) values(p_room,auth.uid(),lower(p_winner)) on conflict(room,uid) do update set winner=excluded.winner;
  select count(*) into cnt from reports where room=p_room and winner=lower(p_winner);
  if cnt>=humans/2+1 then
    insert into finals(room) values(p_room) on conflict do nothing;
    for h in select * from jsonb_array_elements(hs) loop
      nk:=lower(h->>'n'); won:=nk=lower(p_winner);
      select data into old from docs where path='ranking/'||nk;
      old:=coalesce(old,jsonb_build_object('nick',h->>'n','pts',1000,'w',0,'g',0,'ban',0));
      insert into docs(path,parent,data) values('ranking/'||nk,'ranking',
        old||jsonb_build_object('pts',greatest(0,(old->>'pts')::int+case when won then 25 else -10 end),'w',(old->>'w')::int+case when won then 1 else 0 end,'g',(old->>'g')::int+1,
        'uid',(select data->>'uid' from docs where path='rooms/'||p_room||'/seats/'||(h->>'s'))))
      on conflict(path) do update set data=excluded.data;
    end loop;
  end if;
end $$;

-- penalizacao por abandono (ranked): so se o jogador estiver mesmo ausente ha mais de 60 s
create or replace function public.penalize(p_room text, p_nick text) returns void language plpgsql security definer set search_path=public as $$
declare r jsonb; hs jsonb; tgt int; lastp timestamptz; old jsonb; nk text:=lower(p_nick);
begin
  if auth.uid() is null or my_seat(p_room) is null then return; end if;
  select data into r from docs where path='rooms/'||p_room;
  if r is null or r->>'mode'<>'ranked' or r->>'humans' is null then return; end if;
  hs:=(r->>'humans')::jsonb;
  if jsonb_array_length(hs)<(r->>'np')::int then return; end if;
  select (e->>'s')::int into tgt from jsonb_array_elements(hs) e where lower(e->>'n')=nk limit 1;
  if tgt is null or tgt=my_seat(p_room) then return; end if;
  select updated_at into lastp from docs where path='rooms/'||p_room||'/presence/'||tgt;
  if lastp is not null and lastp>now()-interval '60 seconds' then return; end if;
  insert into pen(room,nick) values(p_room,nk) on conflict do nothing;
  if not found then return; end if;
  select data into old from docs where path='ranking/'||nk;
  old:=coalesce(old,jsonb_build_object('nick',p_nick,'pts',1000,'w',0,'g',0,'ban',0));
  insert into docs(path,parent,data) values('ranking/'||nk,'ranking',
    old||jsonb_build_object('pts',greatest(0,(old->>'pts')::int-30),'ban',(extract(epoch from now())*1000+600000)::bigint,'g',(old->>'g')::int+1))
  on conflict(path) do update set data=excluded.data;
end $$;

-- dados sorteados pelo servidor (so em sequencia; todos leem o mesmo resultado)
create or replace function public.draw_dice(p_room text, p_r int) returns jsonb language plpgsql security definer set search_path=public as $$
declare cur jsonb; n int; d jsonb;
begin
  if auth.uid() is null or my_seat(p_room) is null then return null; end if;
  select data into cur from docs where path='rooms/'||p_room||'/dice/'||p_r;
  if cur is not null then return cur; end if;
  select count(*) into n from docs where parent='rooms/'||p_room||'/dice';
  if p_r<>n then return null; end if;
  d:=jsonb_build_object('d',jsonb_build_array(1+floor(random()*6)::int,1+floor(random()*6)::int));
  insert into docs(path,parent,data) values('rooms/'||p_room||'/dice/'||p_r,'x',d) on conflict do nothing;
  select data into cur from docs where path='rooms/'||p_room||'/dice/'||p_r;
  return cur;
end $$;

grant usage on schema public to authenticated;
grant select,insert,update,delete on public.docs to authenticated;
grant execute on function public.doc_merge(text,jsonb), public.doc_acquire(text,text,int), public.report_result(text,text), public.penalize(text,text), public.draw_dice(text,int) to authenticated;

-- tempo real (so no Supabase)
do $$ begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime') then
    begin alter publication supabase_realtime add table public.docs; exception when duplicate_object then null; end;
  end if;
end $$;
