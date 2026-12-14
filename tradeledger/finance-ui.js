'use strict';
function ledgerOptions() {
  return products.map(p=>'<option value="'+productId(p)+'">'+esc([p.ms,p.en,p.pack_size,p.serial].filter(Boolean).join(' · '))+'</option>').join('');
}
function financeSubmit(form, save) {
  const id=crypto.randomUUID();
  form.onsubmit=async event=>{
    event.preventDefault();const submit=form.querySelector('[type=submit]');submit.disabled=true;
    try{await save(new FormData(form),id);}catch(error){message(error.message);}finally{submit.disabled=false;}
  };
}
async function financeScreen(page,version) {
  const endpoint='/rest/v1/tradeledger_';
  const query='?select=*,tradeledger_invoice_lines(*),tradeledger_cash_events(*)&order=issued_at.desc&limit=100';
  const invoices=await request(endpoint+'invoices'+query);
  if(version!==pageVersion)return;
  if(page==='Orders') {
    content.insertAdjacentHTML('beforeend','<form id="invoice"><label>Outlet<input name="outlet" maxlength="100" required></label><div id="lines"></div><button type="button" id="add-line">Add product</button> <button type="submit">Save order</button></form>');
    const form=content.querySelector('#invoice'), lines=form.querySelector('#lines');
    function add(){
      const div=document.createElement('fieldset');div.innerHTML='<label>Product<select name="product">'+ledgerOptions()+'</select></label><label>Unit<select name="unit"><option value="piece">Piece</option><option value="carton">Carton</option></select></label><label>Quantity<input name="quantity" type="number" min="1" max="2147483647" required value="1"></label><button type="button">Remove line</button>';
      div.querySelector('button').onclick=()=>{if(lines.children.length>1)div.remove();};lines.append(div);
    }
    add();form.querySelector('#add-line').onclick=add;
    financeSubmit(form,async(data,id)=>{
      const items=Array.from(lines.children,row=>{
        const p=products.find(v=>productId(v)===row.querySelector('[name=product]').value);
        const unit=row.querySelector('[name=unit]').value;
        if(!p||p.price==null)throw Error('Set the product selling price before ordering.');
        if(unit==='carton'&&!p.units_per_carton)throw Error('This product has no verified carton size.');
        return {page:p.page,slot:p.slot,unit,quantity:Number(row.querySelector('[name=quantity]').value)};
      });
      await request('/rest/v1/rpc/tradeledger_issue_invoice','POST',{request_id:id,shop:data.get('outlet'),items});
      if(version===pageVersion)await navigate('Orders');
    });
  }else{
    const expenses=await request(endpoint+'expenses?select=description,amount,recorded_at&order=recorded_at.desc&limit=100');if(version!==pageVersion)return;
    content.insertAdjacentHTML('beforeend','<form id="expense"><h3>Record expense</h3><label>Description<input name="memo" maxlength="200" required></label><label>Amount<input name="spent" required type="number" min="0.01" step="0.01"></label><button type="submit">Save expense</button></form><section class="panel"><h3>Recent expenses</h3><ul>'+expenses.map(e=>'<li>'+esc(e.description)+' · '+esc(e.amount)+'</li>').join('')+'</ul></section>');
    financeSubmit(content.querySelector('#expense'),async(data,id)=>{await request('/rest/v1/rpc/tradeledger_record_expense','POST',{request_id:id,memo:data.get('memo'),spent:Number(data.get('spent'))});if(version===pageVersion)await navigate(page);});
  }
  for(const invoice of invoices){
    const lines=invoice.tradeledger_invoice_lines, receipts=invoice.tradeledger_cash_events;
    const billedCents=lines.reduce((n,l)=>n+Math.round(Number(l.selling_per_piece)*100)*l.quantity*l.pieces_per_unit,0);
    const paidCents=receipts.reduce((n,r)=>n+Math.round(Number(r.amount)*100),0),due=(billedCents-paidCents)/100;
    const delivered=receipts.some(r=>r.kind==='delivery'),section=document.createElement('section');section.className='panel';
    section.innerHTML='<h3>'+esc(invoice.outlet)+'</h3><ul>'+lines.map(l=>'<li>'+esc(l.product_name)+' · '+esc(l.quantity)+' '+esc(l.unit)+' × '+esc(l.pieces_per_unit)+' pcs · '+esc(l.selling_per_piece)+' / pc</li>').join('')+'</ul><p>Billed '+(billedCents/100).toFixed(2)+' · Collected '+(paidCents/100).toFixed(2)+' · '+(delivered?'Due ':'Outstanding ')+due.toFixed(2)+'</p>';content.append(section);
    if(delivered && due<=0)continue;
    const form=document.createElement('form');form.innerHTML='<label>Amount actually collected<input name="amount" type="number" min="'+(delivered?'0.01':'0')+'" max="'+due.toFixed(2)+'" step="0.01" required></label><button type="submit">'+(delivered?'Collect due':'Record delivery')+'</button>';section.append(form);
    financeSubmit(form,async(data,id)=>{await request('/rest/v1/rpc/tradeledger_record_cash','POST',{request_id:id,invoice_id:invoice.id,event_kind:delivered?'collection':'delivery',collected:Number(data.get('amount'))});if(version===pageVersion)await navigate(page);});
  }
}
function sourcingSettings(section){
  const form=document.createElement('form');form.innerHTML='<h3>Internal sourcing</h3><label>Product<select name="product">'+ledgerOptions()+'</select></label><label>Sourcing cost per piece<input type="number" min="0" step="0.01" required name="cost"></label><button type="submit">Save cost</button>';
  section.append(form);
  financeSubmit(form,async data=>{const p=products.find(x=>productId(x)===data.get('product'));await request('/rest/v1/rpc/tradeledger_save_cost','POST',{product_page:p.page,product_slot:p.slot,amount:Number(data.get('cost'))});message('Internal sourcing cost saved.');});
}
