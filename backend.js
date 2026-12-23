/* Ligação do jogo ao Supabase. Só atua fora do Claude e quando config.js está preenchido. */
(function(){
  if(window.claude||!window.ARQ_CONFIG||!window.ARQ_CONFIG.url||!window.supabase)return;
  const sb=window.supabase.createClient(ARQ_CONFIG.url,ARQ_CONFIG.key,{auth:{persistSession:true,autoRefreshToken:true}});
  let ready=null;
  const auth=()=>ready||(ready=(async()=>{
    let r=await sb.auth.getSession(),s=r.data&&r.data.session;
    if(!s){r=await sb.auth.signInAnonymously();if(r.error)throw r.error;s=r.data.session}
    return s.user})());
  const parentOf=p=>p.split('/').slice(0,-1).join('/');
  const snap=(path,row)=>({id:path.split('/').pop(),exists:!!row,data:()=>row?JSON.parse(JSON.stringify(row.data)):undefined,metadata:{}});
  const chan=(name,filter,fn)=>{const ch=sb.channel(name+'-'+Math.random().toString(36).slice(2)).on('postgres_changes',{event:'*',schema:'public',table:'docs',filter},fn).subscribe();return()=>{try{sb.removeChannel(ch)}catch(e){}}};
  function doc(path){
    const get=async()=>{await auth();const{data,error}=await sb.from('docs').select('data').eq('path',path).maybeSingle();if(error)throw error;return snap(path,data)};
    return{id:path.split('/').pop(),path,get,
      set:async d=>{await auth();const{error}=await sb.from('docs').upsert({path,data:d,parent:parentOf(path)});if(error)throw error},
      update:async d=>{await auth();const{data,error}=await sb.rpc('doc_merge',{p_path:path,p_patch:d});if(error)throw error;if(!data)throw new Error('nodoc')},
      delete:async()=>{await auth();const{error}=await sb.from('docs').delete().eq('path',path);if(error)throw error},
      acquire:async(o)=>{const u=await auth();const{data,error}=await sb.rpc('doc_acquire',{p_path:path,p_holder:String(u.id),p_ttl:(o&&o.ttlMs)||30000});if(error)throw error;return{acquired:!!data}},
      onSnapshot:cb=>{let off=chan('d',`path=eq.${path}`,()=>get().then(cb).catch(()=>{}));get().then(cb).catch(()=>{});return()=>off()}};
  }
  function collection(path){
    const list=async()=>{await auth();const{data,error}=await sb.from('docs').select('path,data').eq('parent',path);if(error)throw error;
      const docs=(data||[]).map(r=>snap(r.path,r));return{docs,size:docs.length,empty:!docs.length,docChanges:()=>[],metadata:{}}};
    return{path,onSnapshot:cb=>{let t=0;const run=()=>{clearTimeout(t);t=setTimeout(()=>list().then(cb).catch(()=>{}),40)};const off=chan('c',`parent=eq.${path}`,run);list().then(cb).catch(()=>{});return()=>off()}};
  }
  const db={doc,collection,rpc:async(n,a)=>{await auth();const{data,error}=await sb.rpc(n,a);if(error)throw error;return data}};
  const user={me:async()=>{const u=await auth();return{id:u.id,email:null,name:''}}};
  const accounts={
    state:async()=>{ready=null;const u=await auth();return{id:u.id,anon:!!u.is_anonymous,email:u.email||null}},
    signUp:async(e,p)=>{const u=await auth();const r=u.is_anonymous?await sb.auth.updateUser({email:e,password:p}):await sb.auth.signUp({email:e,password:p});if(r.error)throw r.error;ready=null;return 'ok'},
    signIn:async(e,p)=>{const r=await sb.auth.signInWithPassword({email:e,password:p});if(r.error)throw r.error;ready=null;return 'ok'},
    google:async()=>{const u=await auth();const o={provider:'google',options:{redirectTo:location.href.split('#')[0]}};const r=u.is_anonymous?await sb.auth.linkIdentity(o):await sb.auth.signInWithOAuth(o);if(r.error)throw r.error},
    signOut:async()=>{await sb.auth.signOut();ready=null}
  };
  window.claude={use:async n=>n=='db'?db:n=='user'?user:n=='auth'?accounts:null};
})();
