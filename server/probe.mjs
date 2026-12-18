// Usage: node probe.mjs INPUT.wav NEW_RUN_DIRECTORY [--live]
// Local only by default. --live explicitly opts in to a billable call via an HTTPS Vela gateway.
import { WebSocket } from 'ws';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { readFile, writeFile, mkdir } from 'node:fs/promises';
import { resolve, join } from 'node:path';
import { setTimeout as wait } from 'node:timers/promises';
import { performance } from 'node:perf_hooks';
import { createGateway } from './gateway.mjs';

function pcm16k(wav) {
  if (wav.toString('ascii',0,4)!=='RIFF'||wav.toString('ascii',8,12)!=='WAVE') throw Error('Expected WAV');
  let fmt, samples;
  for (let cursor=12;cursor+8<=wav.length;) {
    const id=wav.toString('ascii',cursor,cursor+4);
    const len=wav.readUInt32LE(cursor+4);
    if(cursor+8+len>wav.length)throw Error('Truncated WAV');
    const data=wav.subarray(cursor+8,cursor+8+len);
    if(id==='fmt ')fmt=data;
    if(id==='data')samples=data;
    cursor+=8+len+(len%2);
  }
  if(!samples?.length||samples.length%2||!fmt||fmt.readUInt16LE()!==1||fmt.readUInt16LE(2)!==1||
    fmt.readUInt16LE(14)!==16||fmt.readUInt32LE(4)!==16000) throw Error('Use a 16 kHz mono PCM16 WAV');
  if(samples.length>30*32000)throw Error('Maximum sample: 30 seconds');
  return samples;
}

function asWav(buf) {
  const hdr=Buffer.alloc(44);
  hdr.write('RIFF');hdr.writeUInt32LE(buf.length+36,4);hdr.write('WAVEfmt ',8);
  hdr.writeUInt32LE(16,16);hdr.writeUInt16LE(1,20);hdr.writeUInt16LE(1,22);
  hdr.writeUInt32LE(24000,24);hdr.writeUInt32LE(48000,28);hdr.writeUInt16LE(2,32);
  hdr.writeUInt16LE(16,34);hdr.write('data',36);hdr.writeUInt32LE(buf.length,40);
  return Buffer.concat([hdr,buf]);
}

async function run() {
  const [source,dest,mode,...extra]=process.argv.slice(2);
  if(!source||!dest||extra.length||(mode&&mode!=='--live'))throw Error('Use: node probe.mjs INPUT.wav NEW_DIRECTORY [--live]');
  const live=mode==='--live';
  const input=pcm16k(await readFile(resolve(source)));
  const dir=resolve(dest);
  await mkdir(dir,{recursive:false});
  const token=live?process.env.VELA_ACCESS_TOKEN:randomBytes(32).toString('base64url');
  let server,ws,timer,started;
  const results={mode:live?'live':'demo-tones',inputMs:input.length/32,clock:'milliseconds since first upload, not speaker measurements',turns:[]};
  const stamp=()=>Math.round(performance.now()-started);
  try {
    let address;
    if (live) {
      const url=new URL(process.env.VELA_URL);
      if(url.protocol!=='https:'||url.origin+'/'!==url.href||!token||token.startsWith('sk-'))throw Error('Use VELA_URL=https://... and an independent VELA_ACCESS_TOKEN');
      address=url.origin;
    } else {
      server=createGateway({VELA_MODE:'demo',VELA_ACCESS_TOKEN:token});
      server.listen(0,'127.0.0.1');
      await once(server,'listening');
      address='http://127.0.0.1:'+server.address().port;
    }
    const auth=value=>({Authorization:'Bearer '+value});
    const res=await fetch(address+'/session',{method:'POST',redirect:'error',signal:AbortSignal.timeout(10000),
      headers:{...auth(token),'Content-Type':'application/json'},body:JSON.stringify({role:'translator',partner:'ar',locked:true})});
    if(!res.ok)throw Error('Session HTTP '+res.status);
    const {ticket}=await res.json();
    ws=new WebSocket(address.replace(/^http/,'ws')+'/live',{headers:auth(ticket),maxPayload:2_000_000,handshakeTimeout:10000});
    const frames=new Map();
    await new Promise((ok,fail)=>{
      timer=setTimeout(()=>fail(Error('Probe timeout')),65000);
      ws.on('error',()=>fail(Error('WebSocket error')));
      ws.on('close',()=>fail(Error('Premature disconnect')));
      ws.on('message',data=>{
        try {
          const e=JSON.parse(data.toString());
          if(e.type==='error')throw Error(e.message);
          if(e.type==='ready'){
            if(started!==undefined||e.demo!==!live)throw Error('Unexpected gateway mode or repeated ready');
            started=performance.now();
            (async()=>{
              for(let pos=0;pos<input.length;pos+=2560){
                await wait(Math.max(0,Math.min(pos+2560,input.length)/32-stamp()));
                if(ws.readyState!==WebSocket.OPEN)return;
                ws.send(input.subarray(pos,pos+2560));
              }
              results.finishSent=stamp();
              ws.send('{"type":"finish"}');
            })().catch(fail);
            return;
          }
          if(e.type==='finished'){
            if(!results.finishSent||!results.turns.length||results.turns.some(t=>!t.done||!t.audioFrames||!t.translation))
              throw Error('No complete output');
            results.finished=stamp();ok();return;
          }
          if(e.type==='source'){
            if(e.id!==results.turns.length+1)throw Error('Out-of-order source');
            results.turns.push({id:e.id,source:e.text,sourceAt:stamp(),audioFrames:0});
            frames.set(e.id,[]);
            return;
          }
          const t=results.turns.at(-1);
          if(!t||e.id!==t.id||t.done)throw Error('Out-of-order response');
          if(e.type==='translation'){
            t.firstCaption??=stamp();
            t.translation=e.text;
          }else if(e.type==='audio'){
            if(t.audioFrames!==e.seq)throw Error('Repeated or missing frame');
            const pcm=Buffer.from(e.pcm,'base64');
            if(!pcm.length||pcm.length%2)throw Error('Invalid PCM');
            t.firstAudio??=stamp();
            t.audioFrames++; frames.get(e.id).push(pcm);
          }else if(e.type==='done'){
            t.done=stamp();t.gatewayOffsets=e.timing;
          }
          else throw Error('Unexpected event');
        }catch(err){fail(err)}
      });
    });
    for(const [n,parts] of frames)await writeFile(join(dir,'turn-'+n+'.wav'),asWav(Buffer.concat(parts)),{flag:'wx'});
    console.log(results.mode,results.turns.map(t=>({id:t.id,firstAudio:t.firstAudio,audioFrames:t.audioFrames})));
  }catch(err){
    results.failed=true;throw err;
  }finally{
    clearTimeout(timer);
    ws?.terminate();
    server?.disconnectAll();server?.close();
    await writeFile(join(dir,'timing.json'),JSON.stringify(results,null,2),{flag:'wx'});
  }
}
run().catch(err=>{console.error('Probe stopped:',err.message);process.exitCode=1});
