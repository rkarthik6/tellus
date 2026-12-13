import {defaults,filterError,indiaToday} from './discovery';
export const dateError=(day:string,today=indiaToday())=>day?filterError({...defaults,match_date:day},today):'Choose a match date.';
export function calendarDays(today:string,offset:number){return Array.from({length:7},(_,i)=>offset+i).filter(i=>i>=0&&i<=90).map(i=>new Date(Date.parse(today+'T00:00:00Z')+i*86400000).toISOString().slice(0,10));}
export const remaining=(expiry:number,now:number)=>Math.max(0,Math.ceil(expiry-now/1000));
export const teamError=(name:string)=>!name.trim()||name.trim().length>80||/[\x00-\x1f\x7f]/.test(name)?'Enter a valid team name (1–80 characters).':'';
const DAY_MS=86400000;
const shortDay=new Intl.DateTimeFormat('en-IN',{timeZone:'UTC',weekday:'short',day:'numeric',month:'short'});
export const dayLabel=(day:string)=>shortDay.format(new Date(day+'T00:00:00Z'));
export function weekOf(day:string,today:string){const diff=Math.round((Date.parse(day+'T00:00:00Z')-Date.parse(today+'T00:00:00Z'))/DAY_MS);return Number.isFinite(diff)&&diff>=0&&diff<=90?Math.min(84,Math.floor(diff/7)*7):0;}
// A session that has already started (IST) cannot be quoted; the server answers 409 "Session already started".
export const sessionStarted=(day:string,start:string,now=Date.now())=>Date.parse(`${day}T${start}:00+05:30`)<=now;
