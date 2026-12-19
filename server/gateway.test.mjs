import { test } from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { randomBytes } from 'node:crypto';
import { WebSocket, WebSocketServer } from 'ws';
import { createGateway } from './gateway.mjs';
import { resampler } from './realtime.mjs';

const code = randomBytes(32).toString('base64url');
const defaults = { role: 'translator', locked: false, partner: 'ar' };
const auth = credential => ({ Authorization: 'Bearer ' + credential });

function inbox(socket) {
  const queue = [];
  const waiting = [];
  socket.on('message', bytes => {
    const value = JSON.parse(bytes);
    if (waiting.length) waiting.shift()(value);
    else queue.push(value);
  });
  return async type => {
    const event = queue.length ? queue.shift() : await new Promise(resolve => waiting.push(resolve));
    assert.equal(event.type, type);
    return event;
  };
}

async function setup(t, env = {}) {
  const server = createGateway({ VELA_ACCESS_TOKEN: code, ...env },
    { openUpstream: () => { throw Error('network forbidden'); } });
  return endpoints(t, server);
}

async function endpoints(t, server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const path = '127.0.0.1:' + server.address().port;
  t.after(() => { server.disconnectAll(); server.close(); server.closeAllConnections(); });
  const health = () => fetch('http://' + path + '/health').then(r => r.json());
  const session = (options = {}, token = code) => fetch('http://' + path + '/session', {
    method: 'POST', headers: { ...auth(token), 'Content-Type': 'application/json' },
    body: JSON.stringify({ ...defaults, ...options })
  });
  const live = async ticket => {
    const ws = new WebSocket('ws://' + path + '/live', { headers: auth(ticket) });
    const read = inbox(ws);
    const post = event => ws.send(JSON.stringify(event));
    await once(ws, 'open');
    return { ws, read, post };
  };
  const start = async options => live((await (await session(options)).json()).ticket);
  return { health, session, live, start };
}

test('gateway fails closed on missing access code, provider credentials, or invalid finite quotas', () => {
  assert.throws(() => createGateway({ VELA_ACCESS_TOKEN:code, VELA_TRANSLATION_PAUSE_MS:60 }), /PAUSE_MS/);
  assert.throws(() => createGateway({}), /ACCESS_TOKEN/);
  assert.throws(() => createGateway({ VELA_MODE:'openai', VELA_ACCESS_TOKEN:code }), /API_KEY/);
  assert.throws(() => createGateway({ VELA_ACCESS_TOKEN:code, VELA_SESSION_SECONDS:0 }), /SECONDS/);
});

test('demo handshake, one-use tickets, role validation and hours-limited connections', { timeout: 5000 }, async t => {
  const { health, session, live } = await setup(t, { VELA_SESSIONS_PER_HOUR:'1' });
  assert.deepEqual(await health(), { ok:true, mode:'demo' });
  assert.equal((await session({}, 'wrong')).status, 401);
  assert.equal((await session({ role:'custom' })).status, 400);
  assert.equal((await session({ partner:'role:attack' })).status, 400);
  const { ticket, expiresIn } = await (await session()).json();
  assert.equal(expiresIn, 30);
  const { ws, read, post } = await live(ticket);
  assert.deepEqual(await read('ready'), { type:'ready', demo:true });
  await assert.rejects(live(ticket), /401/);
  post({ type:'finish' });
  await read('finished');
  await once(ws, 'close');
  assert.equal((await session()).status, 429);
});

test('demo voice boundaries + typed partner following and no outbound calls', { timeout: 5000 }, async t => {
  const { start } = await setup(t);
  const { ws, read, post } = await start();
  await read('ready');
  for (let i = 0; i < 4; i++) {
    if (i === 1) post({ type:'text', text:'每辆 480 美元，不含运费。' });
    else {
      for (let j = 0; j < 3; j++) ws.send(Buffer.alloc(2560, 34));
      for (let j = 0; j < 5; j++) ws.send(Buffer.alloc(2560));
    }
    assert.equal((await read('source')).id, i + 1);
    const text = (await read('translation')).text;
    if (i === 1) assert.match(text,/480/);
    if (i === 3) assert.match(text,/15 días/);
    const audio = await read('audio');
    assert.equal(audio.lang,['zh','ar','zh','es'][i]);
    assert.equal(audio.seq,0);
    assert.equal(Buffer.from(audio.pcm,'base64').length,9600);
    assert.equal((await read('done')).id,i+1);
  }
  post({ type:'finish' });
  await read('finished');
});

test('16-to-24k PCM conversion is independent of chunk boundaries', () => {
  const pcm = Buffer.alloc(32_000);
  for (let i = 0; i < pcm.length; i += 2) pcm.writeInt16LE(i - 16000, i);
  const target = resampler()(pcm), streaming = resampler(), chunks = [];
  for (let i = 0; i < pcm.length; i += 254) chunks.push(streaming(pcm.subarray(i, i+254)));
  assert.deepEqual(Buffer.concat(chunks),target);
  assert.equal(target.length,47998);
  assert.equal(target.readInt16LE(24000),0);
});

async function upstream(t, options = {}) {
  const wss = new WebSocketServer({ host:'127.0.0.1', port:0 });
  t.after(() => { for (const ws of wss.clients) ws.terminate(); wss.close(); });
  await once(wss,'listening');
  const server = createGateway({
    VELA_MODE:'openai', OPENAI_API_KEY:'not-a-key', VELA_ACCESS_TOKEN:code
  }, { openUpstream: () => new WebSocket('ws://127.0.0.1:' + wss.address().port) });
  const { start } = await endpoints(t,server);
  const relay = new Promise(resolve => {
    wss.once('connection', ws => resolve({ ws, consume:inbox(ws), emit:event => ws.send(JSON.stringify(event)) }));
  });
  const phone = await start(options);
  const { ws, consume, emit } = await relay;
  const { session } = await consume('session.update');
  assert.equal(session.audio.input.turn_detection.create_response,false);
  assert.equal(session.audio.input.turn_detection.silence_duration_ms, options.role === 'custom' ? 380 : 220);
  assert.equal(session.audio.input.transcription.language,undefined);
  assert.deepEqual(session.tools,[]);
  emit({ type:'session.updated' });
  assert.equal((await phone.read('ready')).demo,false);
  return { ...phone, consume, emit, serverSocket:ws };
}

function finishResponse(emit,id,text) {
  const response = { id:'response_' + id, metadata:{vela_id:String(id)}, status:'completed' };
  const response_id = response.id;
  emit({ type:'response.created', response });
  emit({ type:'response.output_audio.delta', response_id, delta:'AQIDBA==' });
  emit({ type:'response.output_audio_transcript.delta', response_id, delta:text[0] });
  emit({ type:'response.output_audio_transcript.done', response_id, transcript:text });
  emit({ type:'response.done', response });
}

test('real relay with local fake model preserves early audio, late ASR, turn order, final silence and drain', { timeout: 5500 }, async t => {
  const { ws,post,read,consume,emit } = await upstream(t);
  ws.send(Buffer.alloc(1280,15));
  const pkt = await consume('input_audio_buffer.append');
  assert.equal(Buffer.from(pkt.audio,'base64').length,1918);
  emit({ type:'input_audio_buffer.speech_started',item_id:'in1' });
  emit({ type:'input_audio_buffer.committed',item_id:'in1' });
  const { response } = await consume('response.create');
  assert.equal(response.input[0].id,'in1');
  emit({ type:'input_audio_buffer.committed',item_id:'in2' });
  emit({ type:'conversation.item.input_audio_transcription.completed',item_id:'in2',transcript:'480 美元。' });
  finishResponse(emit,1,'多少钱？');
  emit({ type:'conversation.item.input_audio_transcription.completed',item_id:'in1',transcript:'كم السعر؟' });
  assert.equal((await read('source')).text,'كم السعر؟');
  assert.equal((await read('audio')).seq,0);
  assert.equal((await read('translation')).text,'多');
  assert.equal((await read('translation')).text,'多少钱？');
  const first=await read('done');
  assert.equal(first.id,1);
  const metrics=first.timing;
  assert.ok(Object.values(metrics).every(Number.isFinite));
  assert.ok(metrics.forwardedAudioMs>=metrics.modelAudioMs && metrics.forwardedAudioMs>=metrics.sourceMs);
  assert.ok(metrics.completeMs>=metrics.forwardedAudioMs);
  await consume('conversation.item.delete');
  const second = await consume('response.create');
  assert.equal(second.response.input.at(-1).id,'in2');
  assert.equal(second.response.input[1].content[0].text,'多少钱？');
  post({ type:'finish' });
  await consume('input_audio_buffer.append');
  await consume('session.update');
  emit({ type:'session.updated' });
  finishResponse(emit,2,'480 دولارًا');
  assert.equal((await read('source')).text,'480 美元。');
  assert.equal((await read('audio')).id,2);
  await read('translation');
  assert.equal((await read('translation')).text,'480 دولارًا');
  assert.equal((await read('done')).id,2);
  await read('finished');
});

test('typed custom assistant message, no upstream leakage on provider errors', { timeout: 5000 }, async t => {
  const { post, read, consume, emit } = await upstream(t,{ role:'custom',instructions:'只回答物流问题' });
  post({type:'text',text:'查个运费'});
  assert.equal((await read('source')).text,'查个运费');
  assert.equal((await consume('response.create')).response.input[0].content[0].text,'查个运费');
  emit({type:'error',error:{message:'some-private-data'}});
  assert.doesNotMatch((await read('error')).message,/some-private-data/);
});

test('premature provider disconnect cannot produce a normal finish', { timeout: 5000 }, async t => {
  const { read,serverSocket } = await upstream(t);
  serverSocket.close();
  assert.match((await read('error')).message,/断开/);
});

test('three consecutive sentences: source before commit, reverse ASR, duplicate commit and no lost first frame', {timeout:5500}, async t=>{
  const {ws,post,read,consume,emit}=await upstream(t,{locked:true});
  const sources=['这是电动三轮车。','每辆四百八十美元。','运费另算。'];
  const translations=['هذه دراجة ثلاثية العجلات كهربائية.','480 دولارًا لكل واحدة.','تُحسب رسوم الشحن بشكل منفصل.'];
  const asr=i=>emit({type:'conversation.item.input_audio_transcription.completed',item_id:'u'+i,transcript:sources[i-1]});
  const commit=i=>emit({type:'input_audio_buffer.committed',item_id:'u'+i});
  ws.send(Buffer.alloc(2560,23));
  await consume('input_audio_buffer.append');
  asr(1); commit(1); commit(1);
  assert.equal((await consume('response.create')).response.input.at(-1).id,'u1');
  finishResponse(emit,1,translations[0]);
  async function check(i){
    assert.deepEqual(await read('source'),{type:'source',id:i,text:sources[i-1]});
    const frame=await read('audio');
    assert.deepEqual([frame.id,frame.seq,frame.pcm],[i,0,'AQIDBA==']);
    await read('translation');
    assert.equal((await read('translation')).text,translations[i-1]);
    assert.equal((await read('done')).id,i);
    assert.equal((await consume('conversation.item.delete')).item_id,'u'+i);
  }
  await check(1); // first turn must drain even before the following utterances
  commit(2);commit(3);asr(3);asr(2);asr(1);
  for (const i of [2,3]){
    assert.equal((await consume('response.create')).response.input.at(-1).id,'u'+i);
    finishResponse(emit,i,translations[i-1]);
    await check(i);
  }
  post({type:'finish'});
  await consume('input_audio_buffer.append');
  await consume('session.update');
  emit({type:'session.updated'});
  await read('finished');
});

test('opt-in long session: ordered 1200-turn loopback, finite turn and duration limits', {timeout:20000}, async t=>{
  assert.throws(()=>createGateway({VELA_ACCESS_TOKEN:code,VELA_SESSION_SECONDS:3601}),/SECONDS/);
  assert.throws(()=>createGateway({VELA_ACCESS_TOKEN:code,VELA_TURNS:1801}),/TURNS/);
  const {start}=await setup(t,{VELA_SESSION_SECONDS:3600,VELA_TURNS:1200});
  const {post,read}=await start();
  await read('ready');
  const pairs=[['كم سعر هذه الدراجة؟','zh'],['每辆 480 美元，不含运费。','ar'],['¿Cuánto tarda la entrega?','zh'],['交期为 15 天。','es']];
  for(let i=1;i<=1200;i++){
    const [text,lang]=pairs[(i-1)%pairs.length];
    post({type:'text',text});
    assert.deepEqual(await read('source'),{type:'source',id:i,text});
    assert.equal((await read('translation')).id,i);
    const audio=await read('audio');
    assert.deepEqual([audio.id,audio.lang,audio.seq],[i,lang,0]);
    assert.equal((await read('done')).id,i);
  }
  post({type:'text',text:pairs[0][0]});
  assert.match((await read('error')).message,/轮数上限/);
});
