const V='muzyka-0800d13f',C='muzyka-covers',F=['./','index.html','manifest.json','icon-192.png','icon-512.png','apple-touch-icon.png'];
// V podmienia scripts/stamp_sw.py (hash plików aplikacji); C (okładki) przeżywa zmianę wersji
self.addEventListener('install',e=>e.waitUntil(caches.open(V).then(c=>c.addAll(F)).then(()=>self.skipWaiting())));
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==V&&x!==C).map(x=>caches.delete(x)))).then(()=>self.clients.claim())));
const nf=(req,ms)=>new Promise((ok,no)=>{const t=setTimeout(()=>no(new Error('timeout')),ms);fetch(req).then(r=>{clearTimeout(t);ok(r)},e=>{clearTimeout(t);no(e)})});
const put=(req,res)=>{const c=res.clone();caches.open(V).then(x=>x.put(req,c))};
// strona rozsyła listę aktualnych okładek, a SW kasuje z cache stare wersje
self.addEventListener('message',e=>{
 const d=e.data;if(!d||d.t!=='covers'||!Array.isArray(d.urls)||!d.urls.length)return;
 const keep=new Set(d.urls);
 e.waitUntil(caches.open(C).then(c=>c.keys().then(ks=>Promise.all(ks.filter(k=>!keep.has(k.url)).map(k=>c.delete(k))))));
});
self.addEventListener('fetch',e=>{
 const q=e.request;
 if(q.method!=='GET')return;
 const u=new URL(q.url);
 // zewnetrzne zadania (np. wyszukiwanie iTunes) idą prosto do sieci, bez cache
 if(u.origin!==location.origin)return;
 // mp3 trafiaja do IndexedDB (robi to index.html), wiec SW ich nie cache'uje drugi raz
 if(u.pathname.includes('/songs/'))return;
 // okladki maja ?v=hash w adresie, wiec wpis jest niezmienny: cache-first po dokladnym URL-u
 if(u.pathname.includes('/covers/')&&u.searchParams.has('v')){
  e.respondWith(caches.open(C).then(c=>c.match(q).then(r=>r||fetch(q).then(res=>{if(res.ok)c.put(q,res.clone());return res}))));
  return;
 }
 // strona i lista piosenek: najpierw siec (max 3 s), offline -> cache. Dzieki temu aktualizacje widac od razu
 if(q.mode==='navigate'||u.pathname.endsWith('/songs.json')||u.pathname.endsWith('/index.html')){
  e.respondWith(nf(q,3000).then(res=>{if(res.ok)put(q,res);return res}).catch(()=>caches.match(q,{ignoreSearch:true}).then(r=>r||caches.match('index.html'))));
  return;
 }
 e.respondWith(caches.match(q,{ignoreSearch:true}).then(r=>{
  const n=fetch(q).then(res=>{if(res.ok)put(q,res);return res}).catch(()=>r);
  return r||n;
 }));
});
