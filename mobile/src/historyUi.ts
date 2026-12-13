export type HistoryTab = 'Upcoming'|'Completed'|'Cancelled'|'Refunds'|'Transactions';
export const historyState = (tab:HistoryTab) => tab==='Upcoming'?'UPCOMING':'COMPLETED';
export const visibleHistory = <T extends {status:string}>(items:T[],tab:HistoryTab) => items.filter(item=>item.status===(tab==='Upcoming'?'CONFIRMED':tab==='Cancelled'?'CANCELLED':'COMPLETED'));
export const adjustment = (minor:number) => minor<0?'Simulated refund':minor>0?'Simulated additional payment':'No price difference';
export const quoteValid = (expiry:number,now:number) => Number.isFinite(expiry)&&expiry>now/1000;
export const canChange = (status:string,day:string,start:string,now:number) => status==='CONFIRMED'&&Date.parse(`${day}T${start}:00+05:30`)>now;
