(function(){
'use strict';
const E=ShopDB.escape,M=n=>new Intl.NumberFormat('mn-MN').format(n)+'₮';
const labels={unpaid:'Хүлээн авахдаа төлнө',awaiting_payment:'Төлбөр хүлээж байна',checking:'Төлбөр шалгаж байна',paid:'Төлбөр баталгаажсан',rejected:'Баримтыг дахин шалгана уу'};
let uploading=false,lastPayment='';
async function renderPayment(token){
 const host=document.getElementById('paymentSection');if(!host||uploading)return;
 try{
  const {data:p,error}=await ShopDB.db().rpc('get_order_payment',{token});if(error)throw error;
  if(!p?.method){host.hidden=true;return}host.hidden=false;
  const signature=JSON.stringify(p);if(lastPayment===signature&&host.innerHTML)return;lastPayment=signature;
  if(p.method==='cod'){host.innerHTML=`<h2>Төлбөр</h2><p>${E(labels[p.status]||p.status)}</p><p>Нийт: <strong>${M(p.amount)}</strong></p>`;return}
  const canUpload=!p.cancelled&&['awaiting_payment','rejected'].includes(p.status);
  host.innerHTML=`<h2>Дансаар төлөх</h2><p class="payment-state">${E(labels[p.status]||p.status)}</p>${p.cancelled?'<p>Захиалга цуцлагдсан. Шилжүүлэг хийх шаардлагагүй. Өмнө төлсөн бол буцаалтын талаар дэлгүүртэй холбогдоно уу.</p>':p.status!=='paid'?`<dl><dt>Банк</dt><dd>${E(p.account.bank)}</dd><dt>Данс / IBAN</dt><dd>${E(p.account.account)}</dd><dt>Данс эзэмшигч</dt><dd>${E(p.account.holder)}</dd><dt>Нийт төлөх</dt><dd><strong>${M(p.amount)}</strong></dd><dt>Гүйлгээний утга</dt><dd><strong>${E(p.reference)}</strong></dd></dl><p>${E(p.account.instructions||'')}</p>`:''}${p.status==='checking'?'<p>Баримт илгээгдсэн. Дэлгүүр дансанд орсон гүйлгээг шалгаж баталгаажуулна.</p>':''}${p.rejection?`<p class="error">${E(p.rejection)}</p>`:''}${canUpload?'<form id="receiptForm"><label>Баримтын зураг оруулах<input name="receipt" type="file" accept="image/jpeg,image/png,image/webp" required></label><p class="muted">JPG, PNG, WEBP · 5 MB хүртэл. Дансны үлдэгдэл, бусад гүйлгээгээ зурагт оруулахгүй байна уу.</p><button class="primary" type="submit">Баримт илгээх</button><p id="receiptError" class="error" role="alert"></p></form>':''}`;
  document.getElementById('receiptForm')?.addEventListener('submit',e=>submitReceipt(e,token));
 }catch(e){host.hidden=false;host.innerHTML='<p class="error">Төлбөрийн мэдээлэл ачаалсангүй.</p><button id="retryPayment">Дахин шалгах</button>';document.getElementById('retryPayment').onclick=()=>renderPayment(token)}
}
async function receiptBase64(file){
 if(!file||!['image/jpeg','image/png','image/webp'].includes(file.type)||file.size>5*1024*1024)throw Error('JPG, PNG, WEBP зураг 5 MB хүртэл байна.');
 const url=URL.createObjectURL(file);
 try{const img=new Image();img.src=url;await img.decode();if(img.width*img.height>40000000)throw Error('Зургийн хэмжээ хэт том байна.');const scale=Math.min(1,1800/Math.max(img.width,img.height));const canvas=document.createElement('canvas');canvas.width=Math.max(1,Math.round(img.width*scale));canvas.height=Math.max(1,Math.round(img.height*scale));const ctx=canvas.getContext('2d');ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(img,0,0,canvas.width,canvas.height);const data=canvas.toDataURL('image/jpeg',0.85).split(',')[1];if(!data||data.length>1398104)throw Error('Зураг хэт том байна. Зөвхөн баримтын хэсгийг тайрч оруулна уу.');return data}finally{URL.revokeObjectURL(url)}
}
async function submitReceipt(e,token){e.preventDefault();if(uploading)return;uploading=true;const form=e.target,b=form.querySelector('button');b.disabled=true;
 try{const data=await receiptBase64(form.elements.receipt.files[0]);const {error}=await ShopDB.db().rpc('submit_payment_receipt',{token,image_base64:data,mime:'image/jpeg'});if(error)throw error;lastPayment='';uploading=false;await renderPayment(token)}catch(error){const target=document.getElementById('receiptError');if(target)target.textContent=error.message||'Баримт илгээгдсэн эсэхийг дахин шалгаарай.'}finally{uploading=false;b.disabled=false}
}
window.ShopPayment={render:renderPayment,labels,isUploading:()=>uploading};
})();
