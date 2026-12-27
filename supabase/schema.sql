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
declare a text[]:=string_to_array(p,'/'); n int:=array_length(string_to_array(p,'/'),1); me text:=auth.uid()::text;
begin
  if me is null then return false; end if;
  if a[1]='nicks' and n=2 then return d->>'uid'=me and a[2]=lower(d->>'nick') and a[2] ~ '^[a-z0-9_-]{3,16}$';
  elsif a[1]='profiles' and n=2 then return a[2]=me;
  elsif a[1]='rooms' and n=2 then return false; -- as salas so sao criadas pela RPC create_room
  elsif a[1]='rooms' and n=4 and a[3]='seats' then
    return d->>'uid'=me and not ranked_block(a[2]) and exists(
      select 1 from docs r where r.path='rooms/'||a[2]
        and coalesce((r.data->>'started')::boolean,false)=false
        and case when a[4] ~ '^[0-5]$' then a[4]::int<coalesce((r.data->>'np')::int,0) else false end);
  elsif a[1]='rooms' and n=4 and a[3]='moves' then
    return false; -- as jogadas passam pela RPC submit_move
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
  elsif a[1]='rooms' and n=2 then return false; -- estado da sala alterado apenas por RPCs
  elsif a[1]='rooms' and n=4 and a[3]='seats' then
    return not coalesce((select (data->>'started')::boolean from docs where path='rooms/'||a[2]),true)
      and (o->>'uid'=me or coalesce((o->>'t')::numeric,0) < extract(epoch from now())*1000-600000);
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
  elsif a[1]='rooms' and n=2 then return false; -- estado da sala alterado apenas por RPCs
  elsif a[1]='rooms' and n=4 and a[3]='seats' then
    return d->>'uid'=me and not ranked_block(a[2])
      and not coalesce((select (data->>'started')::boolean from docs where path='rooms/'||a[2]),true);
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
  elsif a[1]='rooms' and n=4 and a[3]='seats' then
    return o->>'uid'=me
      and not coalesce((select (data->>'started')::boolean from docs where path='rooms/'||a[2]),true);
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

-- estado de turno mantido pelo servidor; o cliente nao pode criar nem alterar estas linhas
create table if not exists public.room_clocks(
  room text primary key,
  move_no int not null default 0,
  phase text not null,
  setup_index int not null default 0,
  turn_seat int not null default 0,
  deadline timestamptz not null,
  enabled boolean not null default false,
  roll_no int not null default 0,
  offer_from int,
  offer_to int
);
create table if not exists public.robbery_draws(
  room text not null,
  move_no int not null,
  hex int not null,
  actor uuid not null,
  choice jsonb not null,
  primary key(room,move_no)
);
create table if not exists public.ranked_stats(
  uid uuid primary key,
  games int not null default 0,
  wins int not null default 0,
  points int not null default 1000
);
create table if not exists public.game_progress(
  uid uuid primary key,
  games int not null default 0
);
create table if not exists public.game_completions(
  room text not null,
  uid uuid not null,
  mode text not null,
  primary key(room,uid)
);
create table if not exists public.match_finals(
  room text primary key,
  winner text not null,
  at timestamptz not null default now()
);
create table if not exists public.season_scores(
  season text not null,
  uid uuid not null,
  nick text not null,
  score int not null default 0,
  wins int not null default 0,
  games int not null default 0,
  primary key(season,uid)
);
create table if not exists public.season_rewards(
  season text not null,
  uid uuid not null,
  cosmetic text not null,
  primary key(season,uid)
);
alter table public.room_clocks enable row level security;
alter table public.robbery_draws enable row level security;
alter table public.ranked_stats enable row level security;
alter table public.game_progress enable row level security;
alter table public.game_completions enable row level security;
alter table public.match_finals enable row level security;
alter table public.season_scores enable row level security;
alter table public.season_rewards enable row level security;

create or replace function public.create_room(p_room text,p_np int,p_mode text)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare seed int;
begin
  if auth.uid() is null or p_room is null or p_room !~ '^[A-Z0-9]{4}$'
     or p_np is null or p_np not between 4 and 6
     or p_mode is null or p_mode not in ('normal','quick','ranked') then return false; end if;
  if p_mode='ranked' and public.is_anon() then return false; end if;
  seed:=floor(random()*2147483647)::int;
  insert into public.docs(path,parent,data) values(
    'rooms/'||p_room,'rooms',
    jsonb_build_object('seed',seed,'np',p_np,'mode',p_mode,
      't',(extract(epoch from clock_timestamp())*1000)::bigint,'started',false,'sdice',1));
  return true;
exception when unique_violation then return false;
end $$;

create or replace function public.start_room(p_room text)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare r jsonb; hs jsonb; np int; n int; unique_players int; seed int; timed boolean;
begin
  if auth.uid() is null or public.my_seat(p_room) is distinct from 0 then return null; end if;
  select data into r from public.docs where path='rooms/'||p_room for update;
  if r is null or r->>'started'<>'false' then return null; end if;
  np:=(r->>'np')::int;
  select coalesce(jsonb_agg(jsonb_build_object('s',split_part(path,'/',4)::int,'n',data->>'nick','skin',coalesce(data->>'skin','classic')) order by split_part(path,'/',4)::int),'[]'::jsonb),
    count(distinct data->>'uid')
    into hs,unique_players from public.docs where parent='rooms/'||p_room||'/seats' and data->>'uid' is not null;
  n:=jsonb_array_length(hs);
  if n<1 or n<>unique_players or n>np or (r->>'mode'='ranked' and n<>np) then return null; end if;
  timed:=n=np;
  update public.docs set data=data||jsonb_build_object('started',true,'humans',hs::text,'started_at',clock_timestamp(),'turn_seconds',90)
    where path='rooms/'||p_room;
  insert into public.room_clocks(room,move_no,phase,setup_index,turn_seat,deadline,enabled,roll_no)
    values(p_room,0,case when timed then 'setup_settle' else 'unrated' end,0,0,clock_timestamp()+interval '90 seconds',timed,0);
  seed:=(r->>'seed')::int;
  return jsonb_build_object('seed',seed,'clock_enabled',timed);
end $$;

create or replace function public.finish_room(p_room text,p_winner text)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare r jsonb; hs jsonb; mode text; humans int; cnt int; h jsonb; v_uid uuid;
begin
  if auth.uid() is null or public.my_seat(p_room) is null or p_winner is null or length(p_winner)>40 then return false; end if;
  select data into r from public.docs where path='rooms/'||p_room for update;
  if r is null or r->>'started'<>'true' then return false; end if;
  if r->>'humans' is null then return false; end if;
  hs:=(r->>'humans')::jsonb;
  if not exists(select 1 from jsonb_array_elements(hs) h
    join public.docs s on s.path='rooms/'||p_room||'/seats/'||(h->>'s')
    where s.data->>'uid'=auth.uid()::text) then return false; end if;
  mode:=r->>'mode';
  if coalesce(r->>'over','false')='true' and lower(r->>'winner')<>lower(p_winner) then return false; end if;
  if mode='ranked' then
    if jsonb_array_length(hs)<>(r->>'np')::int
       or not exists(select 1 from jsonb_array_elements(hs) h where lower(h->>'n')=lower(p_winner)) then return false; end if;
  end if;
  if coalesce(r->>'over','false')<>'true' then
    update public.docs set data=data||jsonb_build_object('over',true,'winner',p_winner,'ended_at',clock_timestamp())
      where path='rooms/'||p_room;
  end if;
  if mode<>'ranked' and r->>'humans' is not null then
    humans:=jsonb_array_length(hs);
    if humans>=2 and coalesce(r->>'unranked','false')<>'true' then
      insert into public.reports(room,uid,winner) values(p_room,auth.uid(),lower(p_winner))
        on conflict(room,uid) do update set winner=excluded.winner;
      select count(*) into cnt from public.reports where room=p_room and winner=lower(p_winner);
      if cnt>=humans/2+1 then
        insert into public.match_finals(room,winner) values(p_room,lower(p_winner)) on conflict do nothing;
        if found then
          for h in select value from jsonb_array_elements(hs) loop
            select nullif(data->>'uid','')::uuid into v_uid from public.docs
              where path='rooms/'||p_room||'/seats/'||(h->>'s');
            if v_uid is not null then
              insert into public.game_completions(room,uid,mode) values(p_room,v_uid,mode) on conflict do nothing;
              if found then
                insert into public.game_progress(uid,games) values(v_uid,1)
                  on conflict(uid) do update set games=public.game_progress.games+1;
              end if;
            end if;
          end loop;
        end if;
      end if;
    end if;
  end if;
  return true;
end $$;

create or replace function public.submit_move(p_room text,p_n int,p_action jsonb)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare c public.room_clocks%rowtype; a jsonb:=p_action; seat int; np int; expected int;
  roomdata jsonb; dice_data jsonb; robbery jsonb; next_phase text; next_index int;
  next_turn int; next_deadline timestamptz; next_roll int; next_offer_from int; next_offer_to int;
begin
  if auth.uid() is null or p_action is null or jsonb_typeof(p_action)<>'object' then return false; end if;
  seat:=public.my_seat(p_room);
  if seat is null then return false; end if;
  select * into c from public.room_clocks where room=p_room for update;
  if not found or c.move_no<>p_n then return false; end if;
  select data into roomdata from public.docs where path='rooms/'||p_room;
  if roomdata is null or roomdata->>'started'<>'true' or coalesce(roomdata->>'over','false')='true' then return false; end if;
  if c.enabled and c.deadline<=clock_timestamp() then return false; end if;
  if coalesce(a->>'k','') not in ('sv','sr','roll','discard','rob','end','to','ta','td','tc','bR','bS','bC','tr','dev','play','kick') then return false; end if;
  next_phase:=c.phase;next_index:=c.setup_index;next_turn:=c.turn_seat;
  next_deadline:=c.deadline;next_roll:=c.roll_no;next_offer_from:=c.offer_from;next_offer_to:=c.offer_to;
  np:=(roomdata->>'np')::int;
  if c.enabled then
    if c.phase in ('setup_settle','setup_road') then
      expected:=case when c.setup_index<np then c.setup_index else 2*np-1-c.setup_index end;
      if seat<>expected then return false; end if;
      if c.phase='setup_settle' and a->>'k'<>'sv' then return false; end if;
      if c.phase='setup_road' and a->>'k'<>'sr' then return false; end if;
    else
      if c.offer_to is not null and a->>'k' not in ('ta','td','tc','kick') then return false; end if;
      if a->>'k' in ('ta','td') then
        if c.offer_to is null or seat<>c.offer_to then return false; end if;
      elsif a->>'k'='tc' then
        if c.offer_from is null or seat<>c.offer_from then return false; end if;
      elsif a->>'k'='kick' then
        if coalesce((a->>'s')::int,-1)<>c.turn_seat then return false; end if;
      elsif a->>'k'='discard' then
        if c.phase<>'discard' then return false; end if;
      elsif seat<>c.turn_seat then return false;
      end if;
      if c.phase='roll' and a->>'k' not in ('roll','kick') then return false; end if;
      if c.phase='active' and a->>'k'='roll' then return false; end if;
      if c.phase='discard' and a->>'k' not in ('discard','rob','kick') then return false; end if;
    end if;
  end if;
  if a->>'k'='roll' then
    if (c.enabled and c.phase<>'roll') or coalesce(a->>'r','') !~ '^[0-9]+$' or (a->>'r')::int<>c.roll_no then return false; end if;
    select data into dice_data from public.docs where path='rooms/'||p_room||'/dice/'||c.roll_no;
    if dice_data is null or dice_data->'d' is distinct from a->'d' then return false; end if;
    if c.enabled then next_phase:=case when (a->'d'->>0)::int+(a->'d'->>1)::int=7 then 'discard' else 'active' end;
    else next_phase:='unrated';end if;
    next_roll:=c.roll_no+1;
  elsif a->>'k'='sv' and c.enabled then
    next_phase:='setup_road';next_deadline:=clock_timestamp()+interval '90 seconds';
  elsif a->>'k'='sr' and c.enabled then
    next_index:=c.setup_index+1;next_deadline:=clock_timestamp()+interval '90 seconds';
    if next_index>=2*np then next_phase:='roll';next_turn:=0;
    else next_phase:='setup_settle';next_turn:=case when next_index<np then next_index else 2*np-1-next_index end;end if;
  elsif a->>'k'='discard' then
    if c.enabled and c.phase<>'discard' then return false; end if;
    if c.enabled then next_deadline:=clock_timestamp()+interval '90 seconds';end if;
  elsif a->>'k'='rob' then
    if a->>'h' is null or coalesce(a->>'h','') !~ '^[0-9]+$' then return false;end if;
    select choice into robbery from public.robbery_draws
      where room=p_room and move_no=p_n and hex=(a->>'h')::int and actor=auth.uid();
    if robbery is null or a->>'v' is distinct from robbery->>'v' or a->>'r' is distinct from robbery->>'r' then return false;end if;
    if c.enabled then next_phase:='active';else next_phase:='unrated';end if;
  elsif a->>'k'='end' and c.enabled then
    if c.phase<>'active' then return false;end if;
    next_phase:='roll';next_turn:=(c.turn_seat+1)%np;next_deadline:=clock_timestamp()+interval '90 seconds';
    next_offer_from:=null;next_offer_to:=null;
  elsif a->>'k'='to' and c.enabled then
    if c.phase<>'active' or coalesce((a->>'t')::int,-1)<0 or (a->>'t')::int>=np or (a->>'t')::int=seat then return false;end if;
    next_offer_from:=seat;next_offer_to:=(a->>'t')::int;
  elsif a->>'k' in ('ta','td','tc') and c.enabled then
    next_offer_from:=null;next_offer_to:=null;
  elsif a->>'k'='kick' and c.enabled then
    next_phase:='unrated';next_deadline:=clock_timestamp()+interval '90 seconds';
    update public.room_clocks set enabled=false where room=p_room;
    update public.docs set data=data||jsonb_build_object('unranked',true) where path='rooms/'||p_room;
  end if;
  insert into public.docs(path,parent,data) values(
    'rooms/'||p_room||'/moves/'||lpad(p_n::text,5,'0'),
    'rooms/'||p_room||'/moves',jsonb_build_object('n',p_n,'p',seat,'a',a::text));
  update public.room_clocks set move_no=p_n+1,phase=next_phase,setup_index=next_index,
    turn_seat=next_turn,deadline=next_deadline,roll_no=next_roll,
    offer_from=next_offer_from,offer_to=next_offer_to where room=p_room;
  return true;
exception when unique_violation then return false;
end $$;

create or replace function public.room_clock(p_room text)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare c public.room_clocks%rowtype;
begin
  if auth.uid() is null or public.my_seat(p_room) is null then return null; end if;
  select * into c from public.room_clocks where room=p_room;
  if not found then return null;end if;
  return jsonb_build_object('enabled',c.enabled,'seat',c.turn_seat,'phase',c.phase,
    'deadline',c.deadline,'server_now',clock_timestamp(),'move_no',c.move_no);
end $$;

create or replace function public.advance_timeout(p_room text,p_actor int,p_stage text)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare c public.room_clocks%rowtype; np int; expected int; next_index int; next_phase text;
  next_turn int; next_deadline timestamptz; a jsonb;
begin
  if auth.uid() is null or public.my_seat(p_room) is null then return false; end if;
  select * into c from public.room_clocks where room=p_room for update;
  if not found or not c.enabled or c.deadline>clock_timestamp() then return false; end if;
  select (data->>'np')::int into np from public.docs where path='rooms/'||p_room;
  if p_stage not in ('setup_settle','setup_road','roll','discard','robber','main') then return false;end if;
  if c.phase in ('setup_settle','setup_road') then
    expected:=case when c.setup_index<np then c.setup_index else 2*np-1-c.setup_index end;
    if p_actor<>expected or p_stage<>c.phase then return false;end if;
  elsif p_stage='roll' then
    if c.phase<>'roll' or p_actor<>c.turn_seat then return false;end if;
  elsif p_stage='discard' then
    if c.phase<>'discard' or p_actor<0 or p_actor>=np then return false;end if;
  elsif p_stage='robber' then
    if c.phase not in ('active','discard') or p_actor<>c.turn_seat then return false;end if;
  elsif p_stage='main' then
    if c.phase<>'active' or p_actor<>c.turn_seat then return false;end if;
  end if;
  a:=jsonb_build_object('k','timeout','stage',p_stage);
  insert into public.docs(path,parent,data) values(
    'rooms/'||p_room||'/moves/'||lpad(c.move_no::text,5,'0'),
    'rooms/'||p_room||'/moves',jsonb_build_object('n',c.move_no,'p',p_actor,'a',a::text));
  next_phase:=c.phase;next_index:=c.setup_index;next_turn:=c.turn_seat;next_deadline:=clock_timestamp()+interval '90 seconds';
  if p_stage='setup_settle' then next_phase:='setup_road';
  elsif p_stage='setup_road' then
    next_index:=c.setup_index+1;
    if next_index>=2*np then next_phase:='roll';next_turn:=0;
    else next_phase:='setup_settle';next_turn:=case when next_index<np then next_index else 2*np-1-next_index end;end if;
  elsif p_stage='robber' then next_phase:='active';
  elsif p_stage in ('roll','main') then next_phase:='roll';next_turn:=(c.turn_seat+1)%np;
  end if;
  update public.room_clocks set move_no=c.move_no+1,phase=next_phase,setup_index=next_index,
    turn_seat=next_turn,deadline=next_deadline,offer_from=null,offer_to=null where room=p_room;
  return true;
exception when unique_violation then return false;
end $$;

create or replace function public.draw_dice(p_room text,p_r int)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare cur jsonb; n int; d jsonb; c public.room_clocks%rowtype; seat int; room_data jsonb;
begin
  if auth.uid() is null or p_r is null or p_r<0 then return null;end if;
  seat:=public.my_seat(p_room);if seat is null then return null;end if;
  select data into room_data from public.docs where path='rooms/'||p_room;
  if room_data is null or room_data->>'started'<>'true' or coalesce(room_data->>'over','false')='true' then return null;end if;
  select * into c from public.room_clocks where room=p_room;
  if not found then return null;end if;
  if c.enabled and (c.phase<>'roll' or c.turn_seat<>seat or c.deadline<=clock_timestamp()) then return null;end if;
  select data into cur from public.docs where path='rooms/'||p_room||'/dice/'||p_r;
  if cur is not null then return cur;end if;
  select count(*) into n from public.docs where parent='rooms/'||p_room||'/dice';
  if p_r<>n then return null;end if;
  d:=jsonb_build_object('d',jsonb_build_array(1+floor(random()*6)::int,1+floor(random()*6)::int));
  insert into public.docs(path,parent,data) values('rooms/'||p_room||'/dice/'||p_r,'x',d) on conflict do nothing;
  select data into cur from public.docs where path='rooms/'||p_room||'/dice/'||p_r;
  return cur;
end $$;

create or replace function public.draw_robbery(p_room text,p_move int,p_hex int,p_options jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare c public.room_clocks%rowtype; seat int; old_choice jsonb; old_hex int;
  opt jsonb; chosen jsonb; n int;
begin
  if auth.uid() is null or p_hex is null or p_hex<0 or p_hex>=37 or p_options is null
     or jsonb_typeof(p_options)<>'array' or jsonb_array_length(p_options)>30 then return null;end if;
  seat:=public.my_seat(p_room);if seat is null then return null;end if;
  select * into c from public.room_clocks where room=p_room;
  if not found or p_move<>c.move_no or (c.enabled and
    (c.turn_seat<>seat or c.phase not in ('active','discard') or c.deadline<=clock_timestamp())) then return null;end if;
  if exists(select 1 from jsonb_array_elements(p_options) as item(value)
    where coalesce(value->>'v','') !~ '^[0-5]$' or coalesce(value->>'r','') not in ('M','T','L','G','O')) then return null;end if;
  select choice,hex into old_choice,old_hex from public.robbery_draws where room=p_room and move_no=p_move;
  if found then if old_hex=p_hex then return old_choice;else return null;end if;end if;
  n:=jsonb_array_length(p_options);
  if n=0 then chosen:=jsonb_build_object('v',null,'r',null);
  else opt:=p_options->floor(random()*n)::int;chosen:=jsonb_build_object('v',(opt->>'v')::int,'r',opt->>'r');end if;
  insert into public.robbery_draws(room,move_no,hex,actor,choice) values(p_room,p_move,p_hex,auth.uid(),chosen);
  return chosen;
exception when unique_violation then
  select choice into old_choice from public.robbery_draws where room=p_room and move_no=p_move and hex=p_hex;
  return old_choice;
end $$;

create or replace function public.ranked_progress()
returns int language sql stable security definer set search_path=public,pg_temp as $$
  select coalesce((select games from public.game_progress where uid=auth.uid()),0)
$$;

create or replace function public.season_leaderboard()
returns jsonb language sql stable security definer set search_path=public,pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('rank',q.pos,'nick',q.nick,'score',q.score,'wins',q.wins,'games',q.games)
    order by q.pos),'[]'::jsonb)
  from (select row_number() over(order by score desc,wins desc,games asc,nick asc) as pos,nick,score,wins,games
    from public.season_scores where season=to_char(now() at time zone 'utc','YYYY-MM')
    order by score desc,wins desc,games asc,nick asc limit 20) q
$$;

create or replace function public.finalize_previous_season()
returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare current_season text:=to_char(now() at time zone 'utc','YYYY-MM');
begin
  insert into public.season_rewards(season,uid,cosmetic)
  select ranked.season,ranked.uid,case ranked.pos when 1 then 'season_gold' when 2 then 'season_silver' else 'season_bronze' end
  from (select season,uid,row_number() over(partition by season order by score desc,wins desc,games asc,nick asc) as pos
    from public.season_scores where season<current_season and games>0) ranked
  where ranked.pos<=3 on conflict(season,uid) do nothing;
end $$;

create or replace function public.unlocked_cosmetics()
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare result jsonb;
begin
  if auth.uid() is null then return '[]'::jsonb;end if;
  perform public.finalize_previous_season();
  select coalesce(jsonb_agg(distinct cosmetic),'[]'::jsonb) into result
    from public.season_rewards where uid=auth.uid();
  return result;
end $$;

create or replace function public.report_result(p_room text,p_winner text)
returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare r jsonb; hs jsonb; humans int; cnt int; h jsonb; nk text; old jsonb; won boolean;
  v_uid uuid; newpts int; season_id text;
begin
  if auth.uid() is null then return;end if;
  select data into r from public.docs where path='rooms/'||p_room for update;
  if r is null or r->>'mode'<>'ranked' or r->>'started'<>'true' or r->>'over'<>'true'
     or coalesce(r->>'unranked','false')='true' or lower(r->>'winner')<>lower(p_winner) or r->>'humans' is null then return;end if;
  hs:=(r->>'humans')::jsonb;humans:=jsonb_array_length(hs);
  if humans<>(r->>'np')::int or public.my_seat(p_room) is null
     or exists(select 1 from public.finals where room=p_room)
     or not exists(select 1 from jsonb_array_elements(hs) h
       join public.docs s on s.path='rooms/'||p_room||'/seats/'||(h->>'s')
       where s.data->>'uid'=auth.uid()::text)
     or not exists(select 1 from jsonb_array_elements(hs) x where lower(x->>'n')=lower(p_winner)) then return;end if;
  insert into public.reports(room,uid,winner) values(p_room,auth.uid(),lower(p_winner))
    on conflict(room,uid) do update set winner=excluded.winner;
  select count(*) into cnt from public.reports where room=p_room and winner=lower(p_winner);
  if cnt<humans/2+1 then return;end if;
  insert into public.finals(room) values(p_room) on conflict do nothing;
  if not found then return;end if;
  season_id:=to_char(now() at time zone 'utc','YYYY-MM');
  for h in select value from jsonb_array_elements(hs) loop
    nk:=lower(h->>'n');won:=nk=lower(p_winner);
    select data into old from public.docs where path='ranking/'||nk;
    old:=coalesce(old,jsonb_build_object('nick',h->>'n','pts',1000,'w',0,'g',0,'ban',0));
    newpts:=greatest(0,coalesce((old->>'pts')::int,1000)+case when won then 25 else -10 end);
    insert into public.docs(path,parent,data) values('ranking/'||nk,'ranking',
      old||jsonb_build_object('pts',newpts,'w',coalesce((old->>'w')::int,0)+case when won then 1 else 0 end,
        'g',coalesce((old->>'g')::int,0)+1,
        'uid',(select data->>'uid' from public.docs where path='rooms/'||p_room||'/seats/'||(h->>'s'))))
      on conflict(path) do update set data=excluded.data;
    select nullif(data->>'uid','')::uuid into v_uid from public.docs where path='rooms/'||p_room||'/seats/'||(h->>'s');
    if v_uid is not null then
      insert into public.game_completions(room,uid,mode) values(p_room,v_uid,'ranked') on conflict do nothing;
      if found then
        insert into public.game_progress(uid,games) values(v_uid,1)
          on conflict(uid) do update set games=public.game_progress.games+1;
      end if;
      insert into public.ranked_stats(uid,games,wins,points) values(v_uid,1,case when won then 1 else 0 end,newpts)
        on conflict(uid) do update set games=public.ranked_stats.games+1,
          wins=public.ranked_stats.wins+case when won then 1 else 0 end,points=excluded.points;
      insert into public.season_scores(season,uid,nick,score,wins,games)
        values(season_id,v_uid,h->>'n',case when won then 25 else 5 end,case when won then 1 else 0 end,1)
        on conflict(season,uid) do update set nick=excluded.nick,score=public.season_scores.score+excluded.score,
          wins=public.season_scores.wins+excluded.wins,games=public.season_scores.games+1;
    end if;
  end loop;
end $$;

revoke all on function public.create_room(text,int,text),public.start_room(text),public.finish_room(text,text),
  public.submit_move(text,int,jsonb),public.room_clock(text),public.advance_timeout(text,int,text),
  public.draw_dice(text,int),public.draw_robbery(text,int,int,jsonb),public.ranked_progress(),
  public.season_leaderboard(),public.finalize_previous_season(),public.unlocked_cosmetics(),public.report_result(text,text) from public,anon;
grant execute on function public.create_room(text,int,text),public.start_room(text),public.finish_room(text,text),
  public.submit_move(text,int,jsonb),public.room_clock(text),public.advance_timeout(text,int,text),
  public.draw_dice(text,int),public.draw_robbery(text,int,int,jsonb),public.ranked_progress(),
  public.season_leaderboard(),public.unlocked_cosmetics(),public.report_result(text,text) to authenticated;
