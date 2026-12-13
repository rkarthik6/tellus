import {useEffect,useRef,useState} from 'react';
import {useAppName} from './branding';
import {View, Pressable, ActivityIndicator, StyleSheet} from 'react-native';
import {palette, EmptyState, Text, TextInput, themed} from './ui';
import {application,ground,reservation,review} from './ownerUi';
import * as Crypto from 'expo-crypto';
import OwnerFeedback from './OwnerFeedback';
type Api=<T>(path:string,method?:string,body?:object)=>Promise<T>;
type Application={id:string;status:string;business_name:string};
type Ground={id:string;name:string;location:string;facilities:string[];areas:string[];team_a_minor:number;team_b_minor:number;full_minor:number;opens:number;closes:number;active:boolean;formats:string[];image_labels:string[]};
type Dashboard={grounds:Ground[];reservations:{id:string;ground_id:string;kind:string;day:string;start:number;end:number;area:string;label:string}[]};
type AuditEntry = {actor:string;operation:string;at:number;target:string};
const base='/demo/owner';
const statusHelp:Record<string,string>={'403':'Permission denied for this role. Refresh status.','404':'Not found. Refresh the dashboard.','409':'Conflicts with an existing reservation, application or state. Refresh and review.','422':'The server rejected the input (check area, hours and that the time is in the future).','503':'Owner simulator is disabled on the backend (PITCHGO_DEMO_OWNER=1).'};
const failure=(e:unknown)=>{const code=e instanceof Error?/\((\d{3})\)/.exec(e.message)?.[1]:undefined;return (code&&statusHelp[code])||(e instanceof Error&&e.message.startsWith('Session expired')?e.message:'Request failed. Check your connection and simulator settings, then refresh status.');};
const istTime=new Intl.DateTimeFormat('en-IN',{timeZone:'Asia/Kolkata',dateStyle:'medium',timeStyle:'short'});
const defaults={city:'Chennai',areas:'Main pitch',facilities:'Parking',formats:'T10, T20',image_labels:'',opens:'6',closes:'22',team_a_minor:'100000',team_b_minor:'100000',full_minor:'200000',start:'10',end:'12',area:'Main pitch'};
function Button({title,onPress,disabled=false}:{title:string;onPress:()=>void;disabled?:boolean}){return <Pressable accessibilityRole="button" accessibilityState={{disabled}} disabled={disabled} onPress={onPress} style={[styles.button,disabled&&{opacity:0.5}]}><Text style={styles.buttonText}>{title}</Text></Pressable>}
function Card({children}:{children:React.ReactNode}){return <View style={styles.card}>{children}</View>}

export default function Owner({api}:{api:Api}){
 const appName=useAppName();
 const [me,setMe]=useState<{roles:string[];application:Application|null}|null>(null),[dashboard,setDashboard]=useState<Dashboard|null>(null),[queue,setQueue]=useState<Application[]>([]),[message,setMessage]=useState(''),[ok,setOk]=useState(false),[busy,setBusy]=useState(false);
 const [fields,setFields]=useState<Record<string,string>>({city:'Chennai',areas:'Main pitch',facilities:'Parking',formats:'T10, T20',image_labels:'',opens:'6',closes:'22',team_a_minor:'100000',team_b_minor:'100000',full_minor:'200000',start:'10',end:'12',area:'Main pitch'});
 const [screen,setScreen]=useState<'dashboard'|'edit'|'reserve'|'admin'>('dashboard');
 const [selected,setSelected]=useState<Ground|null>(null);
 const [editing,setEditing]=useState<Ground|null>(null);
 const [audit,setAudit]=useState<AuditEntry[]|null>(null);
 const pending=useRef(false);
 const requests=useRef(new Map<string,string>());
 const refresh=async()=>{const m=await api<{roles:string[];application:Application|null}>(base+'/me');setMe(m);setDashboard(null);setQueue([]);setDashboard(m.roles.includes('OWNER')?await api<Dashboard>(base+'/dashboard'):null);setQueue(m.roles.includes('ADMIN')?await api<Application[]>(base+'/admin/applications'):[]);};
 const run=async(fn:()=>Promise<unknown>)=>{if(pending.current)return;pending.current=true;setBusy(true);setMessage('');setOk(false);try{await fn();}catch(e){setMessage(failure(e));}finally{pending.current=false;setBusy(false);}};
 useEffect(()=>{void run(refresh);},[]);
 const input=(key:string,label:string)=><View key={key}><Text style={styles.label}>{label}</Text><TextInput editable={!busy} accessibilityLabel={label} style={styles.input} value={fields[key]||''} onChangeText={v=>setFields(f=>({...f,[key]:v}))}/></View>;
 const post=(path:string,body:object,method='POST')=>run(async()=>{
  const fingerprint=JSON.stringify([path,method,body]);
  const requestId=requests.current.get(fingerprint) ?? Crypto.randomUUID();
  requests.current.set(fingerprint,requestId);
  await api(base+path,method,{...body,request_id:requestId});
  await refresh();
  setOk(true);setMessage('Saved successfully.');
  if(path==='/grounds'||method==='PATCH'||path.endsWith('/reservations'))setScreen('dashboard');
  requests.current.delete(fingerprint);
  setAudit(null);
 });
 const validate=(fn:()=>void)=>{try{setMessage('');setOk(false);fn();}catch(e){setMessage(e instanceof Error?e.message:'Invalid input.');}};
 const save=()=>validate(()=>{void post(editing?'/grounds/'+editing.id:'/grounds',ground(fields,editing?.active??true),editing?'PATCH':'POST');});
 const openEdit=(g:Ground|null)=>{setEditing(g);setFields(g?{...defaults,...Object.fromEntries(Object.entries(g).map(([k,v])=>[k,String(v)]))}:defaults);setScreen('edit');};
 const openReserve=(g:Ground)=>{setSelected(g);setFields({...defaults,area:g.areas[0],start:String(g.opens),end:String(g.opens+1)});setScreen('reserve');};
 const owner=me?.roles.includes('OWNER'),admin=me?.roles.includes('ADMIN');
 return <View style={{gap:12}}>
 <View style={styles.hero}><Text accessibilityRole="header" style={styles.heroTitle}>{appName} Partner</Text><Text style={{color:palette.onPrimary}}>Manage your cricket grounds</Text><Text style={{color:palette.accent}}>Development only · No real reservations or funds</Text></View>
 <Button title="Refresh status" disabled={busy} onPress={()=>void run(refresh)}/>{busy&&<ActivityIndicator accessibilityLabel="Loading partner workspace" color={palette.action}/>}{!!message&&<Text accessibilityLiveRegion="polite" style={{color:ok?palette.action:palette.danger,fontWeight:'600'}}>{message}</Text>}
 {me&&!me.application&&<Card><Text style={styles.heading}>Register your business</Text>{input('business_name','Business name')}{input('contact_name','Contact name')}{input('phone','Phone with country code')}{input('city','City')}<Button title="Submit owner application" disabled={busy} onPress={()=>validate(()=>{void post('/applications',application(fields));})}/></Card>}
 {me?.application&&<Card><Text style={styles.heading}>{me.application.business_name}</Text><Text style={styles.label}>Verification: {me.application.status}</Text>{!owner&&<Text>Owner tools require administrative approval. Contact the administrator for rejected or suspended applications.</Text>}</Card>}
 {owner&&<Button title="Owner dashboard" disabled={busy} onPress={()=>setScreen('dashboard')}/>}{admin&&<Button title="Administrative review" disabled={busy} onPress={()=>setScreen('admin')}/>}
 {admin&&screen==='admin'&&<Card><Text style={styles.heading}>Application review</Text>{input('reason','Review reason')}{queue.length===0&&<EmptyState title="No applications" description="Applications appear here when submitted."/>}{queue.map(a=><View key={a.id} style={styles.section}><Text style={styles.label}>{a.business_name} — {a.status}</Text>{(a.status==='PENDING'?['APPROVED','REJECTED']:a.status==='APPROVED'?['SUSPENDED']:[]).map(decision=><Button key={decision} title={decision} disabled={busy} onPress={()=>validate(()=>{void post('/admin/applications/'+a.id+'/review',review(fields.reason,decision));})}/>)}</View>)}<Button title="View audit history" disabled={busy} onPress={()=>void run(async()=>setAudit(await api<AuditEntry[]>(base+'/admin/audit')))}/>{audit?.length===0&&<Text>No audited operations.</Text>}{audit?.map((a,i)=><Text key={i}>{a.operation} · {istTime.format(new Date(a.at*1000))} IST</Text>)}</Card>}
 {owner&&dashboard&&screen==='dashboard'&&<><Card><Text style={styles.heading}>Owner dashboard</Text><Text style={styles.label}>{dashboard.grounds.length} grounds · {dashboard.reservations.length} reservations</Text><Button title="Add ground" disabled={busy} onPress={()=>openEdit(null)}/></Card><OwnerFeedback api={api}/>{dashboard.grounds.length===0&&<EmptyState title="No grounds yet" description="Add your first cricket ground."/>}{dashboard.grounds.map(g=><Card key={g.id}><Text style={styles.heading}>{g.name}</Text><Text>{g.location} · {g.active?'Active':'Inactive'}</Text><Text>{g.areas.join(', ')} · {g.opens}:00–{g.closes}:00 IST</Text><Text>Full session ₹{(g.full_minor/100).toFixed(2)}</Text><Button title="Edit ground" disabled={busy} onPress={()=>openEdit(g)}/><Button title={g.active?'Deactivate':'Activate'} disabled={busy} onPress={()=>{const {id,organization_id,...data}=g as Ground&{organization_id?:string};void post('/grounds/'+id,{...data,active:!g.active},'PATCH');}}/><Button title="Manual booking / maintenance" disabled={busy||!g.active} onPress={()=>openReserve(g)}/></Card>)}<Card><Text style={styles.heading}>Reservation history</Text>{dashboard.reservations.length===0&&<Text>No simulated reservations.</Text>}{dashboard.reservations.map(r=><View key={r.id} style={styles.section}><Text style={styles.label}>{r.kind==='MANUAL'?'Manual booking':'Maintenance'} · {dashboard.grounds.find(g=>g.id===r.ground_id)?.name}</Text><Text>{r.label} · {r.area}</Text><Text>{r.day} · {r.start}:00–{r.end}:00 IST</Text></View>)}</Card></>}
 {owner&&screen==='edit'&&<Card><Text style={styles.heading}>{editing?'Edit ground':'New ground'}</Text>{input('name','Ground name')}{input('location','Location')}{input('areas','Playing areas (comma separated)')}{input('facilities','Facilities (comma separated)')}{input('formats','Formats (T10, T20, ODI, TEST)')}{input('image_labels','Image labels (metadata only)')}<Text style={styles.heading}>Pricing (integer paise)</Text>{input('full_minor','Full ground price')}<Text style={styles.heading}>Operating hours (IST)</Text>{input('opens','Opening hour 0–23')}{input('closes','Closing hour 1–24')}<Button title="Save ground" disabled={busy} onPress={save}/><Button title="Back to dashboard" disabled={busy} onPress={()=>setScreen('dashboard')}/></Card>}
 {owner&&screen==='reserve'&&selected&&<Card><Text style={styles.heading}>{selected.name}</Text><Text>Choose playing area</Text>{selected.areas.map(a=><Button key={a} title={(fields.area===a?'✓ ':'')+a} disabled={busy} onPress={()=>setFields(f=>({...f,area:a}))}/>)}{input('day','Date YYYY-MM-DD')}{input('start','Start hour IST')}{input('end','End hour IST')}{input('label','Reservation label')}{(['MANUAL','MAINTENANCE'] as const).map(kind=><Button key={kind} title={kind==='MANUAL'?'Create simulated manual booking':'Create maintenance closure'} disabled={busy} onPress={()=>validate(()=>{const current=dashboard?.grounds.find(g=>g.id===selected.id);if(!current)throw Error('Refresh ground status.');void post('/grounds/'+selected.id+'/reservations',reservation(fields,current,kind));})}/>)}<Button title="Back to dashboard" disabled={busy} onPress={()=>setScreen('dashboard')}/></Card>}
 <Text style={{color:palette.muted}}>KYC uploads, payouts and customer inventory integration are not available.</Text></View>;
}
const styles=themed(() => StyleSheet.create({hero:{backgroundColor:palette.primary,padding:18,borderRadius:18,gap:8},heroTitle:{color:palette.onPrimary,fontSize:24,fontWeight:'800'},card:{backgroundColor:palette.surface,borderRadius:16,padding:16,gap:12},heading:{fontSize:18,fontWeight:'700',color:palette.action},label:{fontWeight:'600',color:palette.ink},input:{borderWidth:1,borderColor:palette.border,borderRadius:10,padding:12,minHeight:48,color:palette.ink},button:{backgroundColor:palette.action,borderRadius:10,minHeight:48,padding:12,justifyContent:'center',alignItems:'center'},buttonText:{color:palette.onAction,fontWeight:'700',textAlign:'center'},section:{gap:8,borderTopWidth:1,borderColor:palette.border,paddingTop:12}}));
