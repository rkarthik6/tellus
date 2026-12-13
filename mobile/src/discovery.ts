export const defaults={city:'',area:'',q:'',match_date:'',slot:'ALL',open_only:false,ball:'',min_price:'',max_price:'',distance:'',opponent_needed:false,sort:'NAME'};
export type Filters=typeof defaults;
export function filterError(f:Filters, today:string):string {
  if(f.match_date){const d=new Date(f.match_date+'T00:00:00Z'); const start=new Date(today+'T00:00:00Z'); if(!/^\d{4}-\d{2}-\d{2}$/.test(f.match_date)||!Number.isFinite(+d)||d.toISOString().slice(0,10)!==f.match_date||+d<+start||+d>+start+90*86400000)return 'Choose a valid match date within the next 90 days.';}
  for(const v of [f.min_price,f.max_price])if(v!==''&&(!/^\d+(\.\d{1,2})?$/.test(v)||Number(v)>1000000))return 'Enter a valid price between ₹0 and ₹10,00,000.';
  if(f.min_price!==''&&f.max_price!==''&&Number(f.min_price)>Number(f.max_price))return 'Minimum price must not exceed maximum price.';
  return '';
}
export function query(f:Filters,p:number){return Object.entries(f).filter(([,v])=>v!=='').map(([k,v])=>encodeURIComponent(k)+'='+encodeURIComponent(k==='min_price'||k==='max_price'?String(Math.round(Number(v)*100)):String(v))).join('&')+'&page='+p+'&page_size=5';}
export function indiaToday(){return new Date(Date.now()+19800000).toISOString().slice(0,10);}
