'use strict';
const $=id=>document.getElementById(id),E=ShopDB.escape;
const statuses={new:'Захиалга ирсэн',confirmed:'Баталгаажсан',preparing:'Бэлтгэж байна',shipping:'Хүргэлтэд гарсан',completed:'Хүргэгдсэн',cancelled:'Цуцалсан'};
const steps=['new','confirmed','preparing','shipping','completed'];
const token=location.hash.slice(1);let order=null,offset=0,busy=false,reviewBusy=false;
const time=s=>new Date(s).toLocaleString('mn-MN',{timeZone:'Asia/Ulaanbaatar',month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit'});
function etaText(o,now=Date.now()+offset){if(o.status==='cancelled')return 'Захиалга цуцлагдсан.';if(o.status==='completed')return 'Хүргэлт дууссан. Баярлалаа!';if(!o.estimated_delivery_at)return 'Дэлгүүр хүрэх хугацааг удахгүй мэдээлнэ.';const minutes=Math.ceil((Date.parse(o.estimated_delivery_at)-now)/60000);return minutes>0?`Ойролцоогоор ${minutes} минутын дараа хүрнэ · ${time(o.estimated_delivery_at)}`:'Тооцоолсон хугацаа өнгөрсөн. Дэлгүүрийн шинэ мэдээллийг хүлээж байна.'}
function render(){const o=order;const current=steps.indexOf(o.status);$('tracking').innerHTML=`<div class="tracking-card"><p>${E(o.order_number)} · ${new Intl.NumberFormat('mn-MN').format(o.total)}₮</p><h2>${E(statuses[o.status]||o.status)}</h2><p class="eta" id="eta">${E(etaText(o))}</p>${o.dispatched_at?`<p>Дэлгүүрээс гарсан: ${time(o.dispatched_at)}</p>`:''}<ol class="tracking-steps">${steps.map((s,i)=>{const h=(o.history||[]).find(x=>x.status===s);return `<li class="${i<=current?'done':''} ${s===o.status?'current':''}" ${s===o.status?'aria-current="step"':''}>${E(statuses[s])}${h?`<small>${time(h.at)}</small>`:''}</li>`}).join('')}</ol><p class="muted">Хугацаа нь дэлгүүрийн тооцоо бөгөөд замын нөхцөлөөс шалтгаалан өөрчлөгдөж болно.</p></div><section id="reviewSection">${o.review?`<h2>Таны үнэлгээ</h2><p>${'★'.repeat(o.review.rating)}${'☆'.repeat(5-o.review.rating)}</p><p>${E(o.review.comment)}</p>`:o.status==='completed'?`<h2>Хүргэлтээ үнэлээрэй</h2><form id="reviewForm" class="review-form"><fieldset><legend>Үнэлгээ</legend><div class="stars">${[1,2,3,4,5].map(n=>`<label><input type="radio" name="rating" value="${n}" required> ${n} ★</label>`).join('')}</div></fieldset><label>Сэтгэгдэл (заавал биш)<textarea name="comment" maxlength="1000" rows="3" placeholder="Хүргэлт ямар байсан бэ?"></textarea></label><p id="reviewError" class="error" role="alert"></p><button class="primary" type="submit">Үнэлгээ илгээх</button></form>`:'<p class="muted">Хүргэлт дууссаны дараа энд үнэлгээ өгөх боломжтой.</p>'}</section>`;$('reviewForm')?.addEventListener('submit',submitReview)}
function trackingSignature(data){const {server_time,...state}=data;return JSON.stringify(state)}
async function trackingRequest(){
 let timeout;
 try{return await Promise.race([ShopDB.db().rpc('get_order_tracking',{token}),new Promise((_,reject)=>{timeout=setTimeout(()=>reject(Error('Холболт удааширлаа. Дахин шинэчилнэ үү.')),10000)})])}finally{clearTimeout(timeout)}
}
async function refresh(manual=false){
 const button=$('refreshTracking'),feedback=$('refreshFeedback');
 if(reviewBusy||window.ShopPayment?.isUploading()){if(manual&&feedback)feedback.textContent='Илгээж дууссаны дараа дахин шинэчилнэ үү.';return}
 if(busy){if(manual&&feedback)feedback.textContent='Захиалгын мэдээллийг шалгаж байна…';return}
 busy=true;button.disabled=true;button.textContent='Шалгаж байна…';button.setAttribute('aria-busy','true');if(manual&&feedback)feedback.textContent='Захиалгын мэдээллийг шалгаж байна…';
 try{
  if(!/^[a-f0-9]{64}$/.test(token))throw Error('Захиалгын холбоос буруу байна. Захиалсны дараа авсан холбоосоо нээнэ үү.');
  const {data,error}=await trackingRequest();if(error)throw error;if(!data)throw Error('Захиалгын мэдээлэл ирсэнгүй. Дахин шинэчилнэ үү.');
  offset=Date.parse(data.server_time)-Date.now();const changed=!order||trackingSignature(order)!==trackingSignature(data);order=data;
  if(changed)render();else if($('eta'))$('eta').textContent=etaText(order);
  // Payment lookup must not block delivery refresh or leave this button disabled.
  Promise.resolve(window.ShopPayment?.render(token)).catch(()=>{});
  $('trackingError').textContent='';$('lastChecked').textContent='Сүүлд шалгасан: '+new Date().toLocaleTimeString('mn-MN',{timeZone:'Asia/Ulaanbaatar',hour:'2-digit',minute:'2-digit',second:'2-digit',hour12:false});
  if(feedback)feedback.textContent=changed?'Захиалгын мэдээлэл шинэчлэгдлээ.':manual?'Шинэчиллээ. Захиалгын төлөв өөрчлөгдөөгүй байна.':feedback.textContent;
 }catch(e){if(!order)$('tracking').textContent='';$('trackingError').textContent=e.message||'Холболт тасарлаа. Дахин шинэчилнэ үү.';if(feedback)feedback.textContent='Шинэчилж чадсангүй.'}
 finally{busy=false;button.disabled=false;button.textContent='Шинэчлэх ↻';button.removeAttribute('aria-busy')}
}
async function submitReview(e){e.preventDefault();reviewBusy=true;const form=e.target,b=form.querySelector('button');b.disabled=true;try{const {error}=await ShopDB.db().rpc('submit_order_review',{token,rating:Number(form.elements.rating.value),comment:form.elements.comment.value});if(error)throw error;order=null;reviewBusy=false;await refresh()}catch(error){$('reviewError').textContent=error.message||'Илгээж чадсангүй.'}finally{reviewBusy=false;b.disabled=false}}
$('refreshTracking').onclick=()=>refresh(true);document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh()});setInterval(()=>{if(!document.hidden&&!(document.activeElement?.closest('#reviewForm, #receiptForm')))refresh()},15000);setInterval(()=>{if(order&&$('eta'))$('eta').textContent=etaText(order)},1000);refresh();
