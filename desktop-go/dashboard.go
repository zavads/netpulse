package main

const dashboardHTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NetPulse</title>
<style>
:root{
  --bg:#16181d; --card:#20242b; --card2:#262b33; --text:#e8eaee; --sub:#9aa1ab;
  --down:#4c9aff; --up:#57c26b; --accent:#ff9f43; --grid:#333a44;
}
@media (prefers-color-scheme: light){
  :root{ --bg:#f2f3f5; --card:#ffffff; --card2:#eef0f3; --text:#1c1e22; --sub:#5d6570; --grid:#dde1e6; }
}
*{box-sizing:border-box;margin:0;padding:0}
body{background:var(--bg);color:var(--text);font:14px/1.45 -apple-system,'Segoe UI',Roboto,Ubuntu,sans-serif;padding:18px;display:flex;justify-content:center}
.wrap{width:100%;max-width:480px;display:flex;flex-direction:column;gap:12px}
.card{background:var(--card);border-radius:14px;padding:14px}
.hdr{display:flex;gap:12px;align-items:center}
.hico{width:40px;height:40px;border-radius:10px;background:linear-gradient(135deg,#4c9aff,#6fd3ff);display:flex;align-items:center;justify-content:center;font-size:20px}
.hname{font-weight:600;font-size:16px}
.hsub{color:var(--sub);font-size:12px}
.speeds{display:grid;grid-template-columns:1fr 1fr;gap:10px}
.sp{border-radius:12px;padding:12px}
.sp.down{background:color-mix(in srgb, var(--down) 12%, var(--card))}
.sp.up{background:color-mix(in srgb, var(--up) 12%, var(--card))}
.sp .lbl{font-size:12px;font-weight:600}
.sp.down .lbl{color:var(--down)} .sp.up .lbl{color:var(--up)}
.sp .val{font-size:22px;font-weight:650;font-variant-numeric:tabular-nums;margin-top:2px}
.tabs{display:flex;background:var(--card2);border-radius:10px;padding:3px;gap:2px}
.tab{flex:1;text-align:center;padding:6px 0;border-radius:8px;cursor:pointer;font-size:13px;color:var(--sub)}
.tab.on{background:var(--down);color:#fff;font-weight:600}
canvas{width:100%;height:150px;display:block;margin-top:10px}
.legend{display:flex;gap:14px;font-size:12px;color:var(--sub);margin-top:6px}
.dot{display:inline-block;width:7px;height:7px;border-radius:50%;margin-right:5px}
.tiles{display:grid;grid-template-columns:1fr 1fr;gap:10px}
.tile{background:var(--card);border-radius:12px;padding:12px}
.tile .t{color:var(--sub);font-size:12px}
.tile .v{font-size:19px;font-weight:650;font-variant-numeric:tabular-nums;margin:2px 0}
.tile .s{color:var(--sub);font-size:12px;font-variant-numeric:tabular-nums}
.strow{display:flex;align-items:center;gap:10px}
.strow .grow{flex:1}
.stbig{font-weight:650;font-variant-numeric:tabular-nums}
.stsub{color:var(--sub);font-size:12px;font-variant-numeric:tabular-nums;margin-top:3px;line-height:1.5}
button{background:var(--card2);color:var(--text);border:0;border-radius:9px;padding:8px 16px;font-size:13px;font-weight:600;cursor:pointer}
button:hover{filter:brightness(1.15)}
.foot{display:flex;justify-content:space-between;color:var(--sub);font-size:12px;padding:0 4px}
.orange{color:var(--accent)}
.sttable{width:100%;border-collapse:collapse;font-size:12px;font-variant-numeric:tabular-nums;margin-top:4px}
.sttable th{text-align:left;color:var(--sub);font-weight:600;padding:3px 8px 3px 0;border-bottom:1px solid var(--grid)}
.sttable td{padding:4px 8px 4px 0;border-bottom:1px solid var(--grid);white-space:nowrap}
.sttable td.net{max-width:180px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.sttable tr:last-child td{border-bottom:0}
</style>
</head>
<body>
<div class="wrap">
  <div class="card hdr">
    <div class="hico" id="hico">↕</div>
    <div style="flex:1;min-width:0">
      <div class="hname" id="netname">…</div>
      <div class="hsub" id="netkind"></div>
      <div class="hsub" id="netaddr"></div>
    </div>
  </div>

  <div class="speeds">
    <div class="sp down"><div class="lbl">↓ Download</div><div class="val" id="dspeed">0 KB/s</div></div>
    <div class="sp up"><div class="lbl">↑ Upload</div><div class="val" id="uspeed">0 KB/s</div></div>
  </div>

  <div class="card">
    <div class="tabs" id="tabs">
      <div class="tab on" data-r="m5">5 min</div>
      <div class="tab" data-r="h1">1 h</div>
      <div class="tab" data-r="h24">24 h</div>
    </div>
    <canvas id="chart"></canvas>
    <div class="legend">
      <span><span class="dot" style="background:var(--down)"></span>Download</span>
      <span><span class="dot" style="background:var(--up)"></span>Upload</span>
    </div>
  </div>

  <div class="tiles">
    <div class="tile"><div class="t">Last 5 min</div><div class="v" id="t_m5">—</div><div class="s" id="s_m5"></div></div>
    <div class="tile"><div class="t">Last hour</div><div class="v" id="t_h1">—</div><div class="s" id="s_h1"></div></div>
    <div class="tile"><div class="t">Last 24 h</div><div class="v" id="t_h24">—</div><div class="s" id="s_h24"></div></div>
    <div class="tile"><div class="t">Today</div><div class="v" id="t_today">—</div><div class="s" id="s_today"></div></div>
  </div>

  <div class="card">
    <div class="strow">
      <div style="font-size:20px">⏱</div>
      <div class="grow">
        <div class="stbig" id="st_main">Speed test</div>
        <div class="stsub" id="st_sub">Measures real link speed (uses ~150 MB)</div>
      </div>
      <button id="st_btn">Run</button>
    </div>
    <div class="stsub" id="st_detail" style="display:none"></div>
  </div>

  <div class="card" id="hist_card" style="display:none">
    <div class="stbig">Speed test history</div>
    <table class="sttable" id="hist_tbl"></table>
  </div>

  <div class="foot"><span id="f_if"></span><span id="f_since"></span></div>
</div>

<script>
let range='m5', data=null;
const $=id=>document.getElementById(id);

function fb(b){ // format bytes
  if(b<1023.5) return b.toFixed(0)+' B';
  if(b<1023.5*1024) return (b/1024).toFixed(0)+' KB';
  if(b<1023.5*1048576){const m=b/1048576;return (m<9.95?m.toFixed(1):m.toFixed(0))+' MB';}
  const g=b/1073741824;return (g<9.995?g.toFixed(2):g.toFixed(1))+' GB';
}
function fs(b){return fb(b)+'/s'}
function fmbps(v){return v==null?'—':(v>=100?v.toFixed(0):v.toFixed(1))+' Mbps'}
function fms(v){return v==null?'—':v.toFixed(0)+' ms'}

document.querySelectorAll('.tab').forEach(t=>t.onclick=()=>{
  range=t.dataset.r;
  document.querySelectorAll('.tab').forEach(x=>x.classList.toggle('on',x===t));
  draw();
});

$('st_btn').onclick=async()=>{
  const running=data&&['ping','download','upload'].includes(data.speed.phase);
  await fetch('/api/speedtest?action='+(running?'cancel':'start'));
  poll();
};

async function poll(){
  try{
    const r=await fetch('/api/stats');
    data=await r.json();
    render();
  }catch(e){}
}

function render(){
  const d=data;
  $('dspeed').textContent=fs(d.down);
  $('uspeed').textContent=fs(d.up);
  $('netname').textContent=d.net.name||'No connection';
  const kinds={wifi:'Wi-Fi',lan:'LAN',mobile:'Cellular',offline:'Offline'};
  $('netkind').textContent=kinds[d.net.kind]||d.net.kind;
  let addr=[];
  if(d.net.localIP)addr.push('IP '+d.net.localIP);
  if(d.net.gateway)addr.push('Router '+d.net.gateway);
  $('netaddr').textContent=addr.join('  ·  ');
  $('hico').textContent=d.net.kind==='wifi'?'📶':(d.net.kind==='lan'?'🔌':'📡');

  for(const k of ['m5','h1','h24','today']){
    const v=d.tiles[k];
    $('t_'+k).textContent=fb(v[0]+v[1]);
    $('s_'+k).textContent='↓ '+fb(v[0])+'   ↑ '+fb(v[1]);
  }

  const sp=d.speed, run=['ping','download','upload'].includes(sp.phase);
  $('st_btn').textContent=run?'Stop':'Run';
  if(sp.phase==='ping'){$('st_main').textContent='Measuring latency & jitter…';$('st_sub').textContent='';}
  else if(sp.phase==='download'){$('st_main').textContent='Download: '+fmbps(sp.downMbps);$('st_sub').textContent='';}
  else if(sp.phase==='upload'){$('st_main').textContent='Upload: '+fmbps(sp.upMbps);$('st_sub').textContent='';}
  else if(sp.phase==='failed'){$('st_main').textContent='Speed test failed — try again';$('st_sub').textContent='';}
  else if(sp.lastRun){
    $('st_main').textContent='↓ '+fmbps(sp.downMbps)+'   ↑ '+fmbps(sp.upMbps);
    $('st_sub').innerHTML='Ping '+fms(sp.pingMs)+' · Jitter '+fms(sp.jitterMs)+'<br>Loaded: ↓ '+fms(sp.loadedDownMs)+' ↑ '+fms(sp.loadedUpMs)+'<br>'+
      [sp.server?('Server '+sp.server):'',sp.clientIP?('IP '+sp.clientIP):'',sp.dataUsedBytes?('used '+fb(sp.dataUsedBytes)):''].filter(Boolean).join(' · ');
  }
  const since=new Date(d.since);
  $('f_since').textContent='Stats since '+since.toLocaleDateString(undefined,{day:'numeric',month:'short'});
  $('f_if').textContent=d.net.iface?('Interface '+d.net.iface):'';
  if(sp.lastRun&&sp.lastRun!==lastSeenTest&&!run){lastSeenTest=sp.lastRun;pollHistory();}
  draw();
}

let lastSeenTest='';
function esc(s){return String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;')}
async function pollHistory(){
  try{
    const r=await fetch('/api/speedtests');
    const recs=await r.json();
    const card=$('hist_card');
    if(!recs.length){card.style.display='none';return;}
    card.style.display='';
    const rows=recs.slice(-12).reverse().map(function(t){
      const d=new Date(t.t);
      const ds=d.toLocaleDateString(undefined,{day:'numeric',month:'short'})+' '+
               d.toLocaleTimeString(undefined,{hour:'2-digit',minute:'2-digit'});
      return '<tr><td>'+ds+'</td><td class="net">'+esc(t.net||'—')+'</td>'+
             '<td>↓ '+fmbps(t.down)+'</td><td>↑ '+fmbps(t.up)+'</td>'+
             '<td>'+fms(t.ping)+'</td><td>'+fms(t.jitter)+'</td>'+
             '<td>'+fms(t.ldown)+' / '+fms(t.lup)+'</td></tr>';
    }).join('');
    $('hist_tbl').innerHTML='<tr><th>Date</th><th>Network</th><th>Down</th><th>Up</th>'+
      '<th>Ping</th><th>Jitter</th><th>Loaded ↓/↑</th></tr>'+rows;
  }catch(e){}
}

function draw(){
  if(!data)return;
  const cv=$('chart'), dpr=window.devicePixelRatio||1;
  const W=cv.clientWidth*dpr, H=150*dpr;
  if(cv.width!==W)cv.width=W;
  if(cv.height!==H)cv.height=H;
  const ctx=cv.getContext('2d');
  ctx.clearRect(0,0,W,H);
  const css=getComputedStyle(document.documentElement);
  const cDown=css.getPropertyValue('--down').trim(), cUp=css.getPropertyValue('--up').trim(), cGrid=css.getPropertyValue('--grid').trim(), cSub=css.getPropertyValue('--sub').trim();

  let pts=[]; const now=Date.now();
  if(range==='m5'||range==='h1'){
    const span=range==='m5'?300e3:3600e3;
    pts=data.seconds.filter(s=>now-new Date(s.t).getTime()<=span)
      .map(s=>({t:new Date(s.t).getTime(), rx:s.rx/(s.dur||1), tx:s.tx/(s.dur||1)}));
  }else{
    const byMin={};
    for(const b of data.minutes) byMin[new Date(b.t).getTime()]=b;
    const start=Math.max(now-86400e3, data.minutes.length?new Date(data.minutes[0].t).getTime():now);
    for(let t=Math.floor(start/60e3)*60e3;t<now;t+=60e3){
      const b=byMin[t];
      pts.push({t, rx:b?b.rx/60:0, tx:b?b.tx/60:0});
    }
  }
  if(pts.length<2){ctx.fillStyle=cSub;ctx.font=(12*dpr)+'px sans-serif';ctx.fillText('Collecting data…',10*dpr,H/2);return;}

  const max=Math.max(1024,...pts.map(p=>Math.max(p.rx,p.tx)))*1.15;
  const x=t=>( (t-pts[0].t)/(pts[pts.length-1].t-pts[0].t) )*(W-46*dpr);
  const y=v=>H-8*dpr-(v/max)*(H-24*dpr);

  ctx.strokeStyle=cGrid;ctx.lineWidth=1;ctx.setLineDash([4*dpr,4*dpr]);
  ctx.fillStyle=cSub;ctx.font=(9*dpr)+'px sans-serif';ctx.textAlign='left';
  for(let i=1;i<=3;i++){const v=max*i/4, yy=y(v);
    ctx.beginPath();ctx.moveTo(0,yy);ctx.lineTo(W-46*dpr,yy);ctx.stroke();
    ctx.fillText(fs(v),W-44*dpr,yy+3*dpr);}
  ctx.setLineDash([]);

  function line(key,color,fill){
    ctx.beginPath();
    pts.forEach((p,i)=>{const xx=x(p.t),yy=y(p[key]); i?ctx.lineTo(xx,yy):ctx.moveTo(xx,yy);});
    ctx.strokeStyle=color;ctx.lineWidth=1.5*dpr;ctx.stroke();
    if(fill){ctx.lineTo(x(pts[pts.length-1].t),y(0));ctx.lineTo(x(pts[0].t),y(0));ctx.closePath();
      ctx.fillStyle=color+'22';ctx.fill();}
  }
  line('rx',cDown,true);
  line('tx',cUp,false);
}

poll();
pollHistory();
setInterval(poll,1000);
</script>
</body>
</html>`
