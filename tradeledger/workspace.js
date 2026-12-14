'use strict';
let api, publishableKey;
async function loadConfig() {
  const response = await fetch('deployment.json', {cache:'no-store'});
  if (!response.ok) throw Error('Workspace connection has not been configured.');
  const config = await response.json();
  if (!/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(config.origin) ||
      !/^sb_publishable_[A-Za-z0-9_-]+$/.test(config.publishableKey)) throw Error('Invalid workspace configuration.');
  api=config.origin; publishableKey=config.publishableKey;
}
const content = document.querySelector('#content');
const nav = document.querySelector('nav');
const notice = document.querySelector('#notice');
const loginMarkup = content.innerHTML;
const screens = ['Catalogue', 'Orders', 'Reports', 'Chat', 'Settings'];
const icons = { Home:'▣', Catalogue:'▤', Orders:'▣', Reports:'▥', Chat:'▢', Settings:'⚙' };
let categories = [];
let artwork = new Map();
const esc = (value = '') => String(value).replace(/[&<>"']/g, char => ({
  '&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#39;'
}[char]));
let token = '', member, settings, products = [], pageVersion = 0;
function message(text) { notice.textContent = text; }
function reset() {
  pageVersion++; token = ''; member = settings = null; products = [];
  document.querySelector('#brand').textContent = 'Member workspace';
  const logo=document.querySelector('#workspace-logo');logo.hidden=true;logo.removeAttribute('src');
  for(const name of artwork.keys())document.body.style.removeProperty('--sheet-'+name);
  artwork.clear();categories=[];
  document.querySelector('#photo div').replaceChildren();document.querySelector('#photo p').textContent='';
  document.body.style.background = ''; nav.hidden = true; nav.replaceChildren();
  document.querySelector('#photo').close(); content.innerHTML = loginMarkup;
  content.querySelector('form').onsubmit = login;
}
// GoTrue refresh tokens rotate. Serialize refreshes between tabs on this origin.
function deviceKey() { return 'tradeledger.device.'+new URL(api).hostname; }
async function deviceSession(allowNew=false) {
  if(!navigator.locks) throw Error('Use a secure browser that supports device sessions.');
  const key=deviceKey();
  return navigator.locks.request(key,async()=>{
    const existing=JSON.parse(localStorage.getItem(key)||'null');
    if(existing && existing.expires_at*1000>Date.now()+45000) return existing;
    if(!existing && !allowNew) throw Error('Open the member selector to continue.');
    const path=existing?'/auth/v1/token?grant_type=refresh_token':'/auth/v1/signup';
    const response=await fetch(api+path,{method:'POST',cache:'no-store',headers:{apikey:publishableKey,'Content-Type':'application/json'},
      body:JSON.stringify(existing?{refresh_token:existing.refresh_token}:{data:{}})});
    if(!response.ok) {
      if(existing && [400,401].includes(response.status)) localStorage.removeItem(key);
      throw Error(existing?'Device session unavailable. Reopen the member selector.':'Device sign-in is unavailable on this project.');
    }
    const session=await response.json();
    if(!session.access_token||!session.refresh_token||!session.expires_in||session.user?.is_anonymous!==true) throw Error('Device sign-in unavailable.');
    const saved={access_token:session.access_token,refresh_token:session.refresh_token,expires_at:Math.floor(Date.now()/1000)+session.expires_in};
    localStorage.setItem(key,JSON.stringify(saved));return saved;
  });
}
async function request(path, method='GET', data) {
  const generation=pageVersion;
  const session=await deviceSession();
  if(generation!==pageVersion)throw Error('Screen changed.');
  token=session.access_token;
  const activeToken = token;
  const response = await fetch(api + path, {method, cache:'no-store',
    headers:{apikey:publishableKey, ...(activeToken ? {Authorization:'Bearer '+activeToken} : {}),
      'Content-Type':'application/json'}, body:data ? JSON.stringify(data) : undefined});
  if (token !== activeToken) throw Error('Session changed.');
  if (response.status === 401 && activeToken) reset();
  if (!response.ok) throw Error('Request declined. Check your account and connection.');
  const text = await response.text();
  return text ? JSON.parse(text) : null;
}
async function login(event) {
  event.preventDefault(); const form = event.currentTarget;
  const data = new FormData(form); form.querySelector('button').disabled = true; message('');
  try {
    await loadConfig();
    const selected=data.get('member');
    const session=await deviceSession(true);token=session.access_token;
    const [device]=await request('/rest/v1/tradeledger_devices?select=code,status');
    if(!device) {
      await request('/rest/v1/tradeledger_devices','POST',{code:selected});
      throw Error('Device request submitted. Continue after the project owner approves this phone.');
    }
    if(device.code!==selected) throw Error('This device is assigned to a different member.');
    if(device.status!=='approved') throw Error(device.status==='pending'?'Device approval is pending.':'Device access has been revoked.');
    const [row] = await request('/rest/v1/tradeledger_members?select=code,display_name,photo,can_manage_settings');
    if (!row || row.code !== data.get('member')) throw Error('This account is not assigned to the selected member.');
    member = {...row,name:row.code+' '+row.display_name};
    [settings] = await request('/rest/v1/tradeledger_settings?select=*');
    if (!settings) throw Error('Workspace settings are unavailable.');
    products = await request('/rest/v1/tradeledger_catalog?select=page,slot,serial,category,ms,en,bn,price,pack_size,units_per_carton&order=page,slot');
    const assets = await request('/rest/v1/tradeledger_artwork?select=name,uri');
    artwork=new Map(assets.filter(a=>/^data:image\/webp;base64,[A-Za-z0-9+/=]+$/.test(a.uri)).map(a=>[a.name,a.uri]));
    for(const [name,uri] of artwork) if(/^p[0-9]+$/.test(name)) document.body.style.setProperty('--sheet-'+name,'url('+uri+')');
    categories=settings.categories;
    if(artwork.has('logo')) {const logo=document.querySelector('#workspace-logo');logo.src=artwork.get('logo');logo.hidden=false;}
    applySettings(); await navigate('Home');
  } catch(error) { reset(); message(error.message); }
}
function applySettings() {
  document.querySelector('#brand').textContent = settings.brand;
}
const label = page => settings.labels?.[page] || page;
const productId = p => p.page+'-'+p.slot;
function links(pages, current) {
  return pages.map(p => '<button type="button" data-page="'+p+'" '+(p===current?'aria-current="page"':'')+'><b aria-hidden="true">'+icons[p]+'</b>'+esc(p==='Home'&&current==='Home'&&pages.length===6?'Dashboard':label(p))+'</button>').join('');
}
function wireLinks(root) { root.querySelectorAll('[data-page]').forEach(b=>b.onclick=()=>navigate(b.dataset.page)); }
function picture(p) {
  return '<span class="picture" style="background-image:var(--sheet-p'+p.page+');background-position:'+(p.slot%5*25)+'% '+(Math.floor(p.slot/5)*100)+'%"></span>';
}
function catalogue() {
  content.innerHTML='<h2>Catalogue</h2><div class="panel"><label>Category<select id="category">'+categories.map(c=>'<option>'+esc(c)+'</option>').join('')+'</select></label><label>Search products by name or serial<input id="query" type="search"></label><label>Product<select id="pick"></select></label></div><div class="products"></div>';
  const query=content.querySelector('#query'), category=content.querySelector('#category'), pick=content.querySelector('#pick'), grid=content.querySelector('.products');
  function draw(updateOptions=true) {
    const term=query.value.trim().toLowerCase();
    const rows=products.filter(p=>p.category===category.value && [p.ms,p.en,p.bn,p.serial].join(' ').toLowerCase().includes(term));
    if(updateOptions) pick.innerHTML='<option value="">All matching products</option>'+rows.map(p=>'<option value="'+productId(p)+'">'+esc([p.ms,p.en,p.bn,p.pack_size,p.serial].filter(Boolean).join(' · '))+'</option>').join('');
    grid.innerHTML=rows.filter(p=>!pick.value||productId(p)===pick.value).map(p=>'<article class="card"><button type="button" data-photo="'+productId(p)+'" aria-label="Enlarge '+esc(p.en)+'">'+picture(p)+'</button><small>'+esc(p.serial)+'</small><h3>'+esc(p.ms)+'</h3>'+(p.ms?'<p>'+esc(p.en)+'</p>':'')+'<p lang="bn">'+esc(p.bn)+'</p><p>Selling price <strong>'+esc(p.price??'')+'</strong></p>'+packDetails(p)+priceEditor(p)+'</article>').join('')||'<p class="panel">No matching products.</p>';
  }
  function packDetails(p) {
    const details=[p.pack_size,p.units_per_carton==null?'':p.units_per_carton+' pcs / carton'].filter(Boolean);
    return details.length ? '<p>'+esc(details.join(' · '))+'</p>' : '';
  }
  function priceEditor(p) {
    if (!member.can_manage_settings) return '';
    return '<form data-price="'+productId(p)+'"><label>Selling price<input type="number" min="0" step="0.01" name="price" value="'+esc(p.price??'')+'"></label><button>Save selling price</button></form>';
  }
  grid.onsubmit=async event=>{
    event.preventDefault();
    const form=event.target, product=products.find(p=>productId(p)===form.dataset.price);
    if(!product || !member?.can_manage_settings)return;
    const value=form.elements.price.value;
    const button=form.querySelector('button');button.disabled=true;
    try {
      product.price=await request('/rest/v1/rpc/tradeledger_set_price','POST',{catalog_page:product.page,catalog_slot:product.slot,new_price:value===''?null:Number(value)});
      draw(false);message('Price saved.');
    } catch(error){message(error.message);} finally{button.disabled=false;}
  };
  query.oninput=category.onchange=()=>draw(); pick.onchange=()=>draw(false); draw();
  grid.onclick=e=>{const button=e.target.closest('[data-photo]');if(!button)return;
    const p=products.find(x=>productId(x)===button.dataset.photo), dialog=document.querySelector('#photo');
    dialog.querySelector('div').innerHTML=picture(p);dialog.querySelector('p').textContent=[p.serial,p.ms,p.en,p.bn].join(' · ');dialog.showModal();};
}
async function navigate(page) {
  const version=++pageVersion; message('');content.scrollTop=0;
  nav.hidden=false;nav.innerHTML=links(['Home','Orders','Catalogue','Reports','Chat'],page);wireLinks(nav);
  content.innerHTML='<h2>'+esc(label(page))+'</h2>';
  if(page==='Home') {
    const order=[...new Set([...settings.tile_order,...screens])].filter(p=>screens.includes(p));
    content.innerHTML='<h2>Dashboard</h2><section class="summary"><div><h3>Business Summary</h3><p>'+esc(member.name)+'</p><dl><div><dt>Today Sales</dt><dd id="sales">—</dd></div><div><dt>Orders</dt><dd id="count">—</dd></div><div><dt>Outlets</dt><dd id="outlets">—</dd></div></dl></div><span id="portrait" aria-label="Member profile"></span></section><div class="tiles">'+links(['Home',...order],page)+'</div>';wireLinks(content);
    const portrait=content.querySelector('#portrait');if(member.photo){const image=new Image();image.alt='Member profile';image.src=member.photo;portrait.append(image);}
    try {
      const [summary]=await request('/rest/v1/rpc/tradeledger_today','POST',{});
      if(pageVersion===version && summary) for(const id of ['sales','count','outlets']) content.querySelector('#'+id).textContent=summary[id]??'—';
    } catch(error){if(pageVersion===version)message(error.message);}
    return;
  }
  if(page==='Catalogue') return catalogue();
  if(page==='Settings') return settingsScreen();
  try {
    const chat=page==='Chat';
    const rows=await request('/rest/v1/tradeledger_'+(chat?'chat':'orders')+'?select=*&order=created_at.desc&limit=100');
    if(version!==pageVersion)return;
    if(page==='Reports') {
      content.insertAdjacentHTML('beforeend','<section class="panel"><h3>Latest 100 orders</h3><p>Orders: '+rows.length+'</p><p>Units: '+rows.reduce((n,r)=>n+r.quantity,0)+'</p></section>');return;
    }
    const inputs=chat?'<label>Message<textarea required name="body" maxlength="2000"></textarea></label>':'<label>Product<select name="product">'+products.map(p=>'<option value="'+productId(p)+'">'+esc([p.ms,p.en,p.pack_size,p.serial].filter(Boolean).join(' · '))+'</option>').join('')+'</select></label><label>Outlet<input name="outlet" maxlength="100"></label><label>Order total (optional)<input name="total" type="number" min="0" step="0.01"></label><label>Quantity<input required type="number" name="quantity" min="1" max="2147483647" value="1"></label>';
    content.insertAdjacentHTML('beforeend','<form>'+inputs+'<button>'+(chat?'Send':'Create order')+'</button></form><section class="panel"><h3>'+(chat?'Messages':'Recent orders')+'</h3><ul>'+rows.map(r=>'<li>'+esc(chat?r.body:(products.find(p=>productId(p)===r.product_id)?.en||r.product_id)+' × '+r.quantity)+'</li>').join('')+'</ul></section>');
    bindForm(async data=>{await request('/rest/v1/tradeledger_'+(chat?'chat':'orders'),'POST',chat?{body:data.get('body').trim()}:{product_id:data.get('product'),quantity:Number(data.get('quantity')),outlet:data.get('outlet').trim()||null,total:data.get('total')===''?null:Number(data.get('total'))});if(version===pageVersion) await navigate(page);});
  }catch(error){if(version===pageVersion || !token)message(error.message);}
}
function bindForm(save) {
  const form=content.querySelector('form');form.onsubmit=async e=>{e.preventDefault();const b=form.querySelector('button');b.disabled=true;
    try{await save(new FormData(form));}catch(error){message(error.message);}finally{b.disabled=false;}};
}
function settingsScreen() {
  content.insertAdjacentHTML('beforeend','<section class="panel"><p>'+esc(member.name)+'</p><button id="logout">Lock workspace</button></section>');
  content.querySelector('#logout').onclick=()=>{reset();message('Workspace locked.');};
  content.querySelector('.panel').insertAdjacentHTML('beforeend','<label>Profile photo<input type="file" accept="image/png,image/jpeg,image/webp" id="profile-photo"></label>');
  content.querySelector('#profile-photo').onchange=async e=>{
    const file=e.target.files[0];if(!file)return;
    try {
      if(file.size>8000000)throw Error('Choose an image smaller than 8 MB.');
      const bitmap=await createImageBitmap(file), canvas=document.createElement('canvas');canvas.width=canvas.height=192;
      const scale=Math.min(192/bitmap.width,192/bitmap.height);
      const width=bitmap.width*scale, height=bitmap.height*scale, context=canvas.getContext('2d');
      context.fillStyle='#e9f2ea';context.fillRect(0,0,192,192);
      context.drawImage(bitmap,(192-width)/2,(192-height)/2,width,height);bitmap.close();
      const photo=canvas.toDataURL('image/jpeg',0.82);
      await request('/rest/v1/tradeledger_members?code=eq.'+member.code,'PATCH',{photo});member.photo=photo;message('Profile photo saved.');
    }catch(error){message(error.message);}
  };
  if(!member.can_manage_settings)return;
  content.insertAdjacentHTML('beforeend','<form><label>Brand subtitle<input name="brand" required maxlength="60" value="'+esc(settings.brand)+'"></label><label>Tile order (comma-separated)<input required name="order" value="'+esc(settings.tile_order.join(', '))+'"></label>'+screens.map(p=>'<label>'+p+' button label<input name="'+p+'" required maxlength="32" value="'+esc(label(p))+'"></label>').join('')+'<button>Save settings</button></form>');
  bindForm(async d=>{const order=d.get('order').split(',').map(s=>s.trim());
    if(order.length!==screens.length||!screens.every(s=>order.includes(s)))throw Error('Include each screen exactly once.');
    const values={brand:d.get('brand').trim(),tile_order:order,labels:Object.fromEntries(screens.map(p=>[p,d.get(p).trim()]))};
    await request('/rest/v1/tradeledger_settings?id=eq.true','PATCH',values);settings={...settings,...values};applySettings();await navigate('Settings');message('Settings saved.');});
}
document.querySelector('#photo button').onclick=()=>document.querySelector('#photo').close();
reset();

document.addEventListener('pointerdown', event => {
  const button=event.target.closest('button');
  if (!button) return;
  button.classList.add('pressed');
  setTimeout(()=>button.classList.remove('pressed'),220);
});

document.addEventListener('visibilitychange',async()=>{
  if(document.hidden || !member)return;
  const selected=member.code;
  try {
    const [row]=await request('/rest/v1/tradeledger_devices?select=code,status');
    if(row?.status==='approved' && row.code===selected)return;
  }catch{}
  reset();message('Reopen the member selector to check device approval.');
});
