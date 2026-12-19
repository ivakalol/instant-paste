const assert = require('node:assert/strict');
const { once } = require('node:events');
const WebSocket = require('ws');

const base = new URL(process.env.SMOKE_URL || 'http://127.0.0.1:3100');
const origin = process.env.SMOKE_ORIGIN || 'https://candidate.example.test';
const sockets = [];
function peer(origin) {
  const socket = new WebSocket(base.href.replace(/^http/, 'ws'), { origin });
  sockets.push(socket);
  const messages = [];
  socket.on('message', (data, binary) => messages.push(binary ? data : JSON.parse(data)));
  return { socket, messages };
}
const send = (peer, message) => peer.socket.send(JSON.stringify(message));
async function receive(peer, match) {
  for (let attempt = 0; attempt < 150; attempt++) {
    const index = peer.messages.findIndex(match);
    if (index >= 0) return peer.messages.splice(index, 1)[0];
    const error = peer.messages.find(message => message.type === 'error');
    if (error) assert.fail('Unexpected protocol error: ' + JSON.stringify(error));
    await new Promise(resolve => setTimeout(resolve, 30));
  }
  assert.fail('Expected WebSocket message did not arrive');
}

async function main() {
  const home = await fetch(base);
  assert.equal(home.status, 200);
  assert.match(await home.text(), /<div id="root"/i);
  assert.equal((await fetch(new URL('/health', base))).status, 401);
  const health = await fetch(new URL('/health', base), {
    headers: { Authorization: 'Basic ' + Buffer.from('test:' + process.env.HEALTH_PASSWORD).toString('base64') },
  });
  assert.equal((await health.json()).status, 'ok');

  const denied = new WebSocket(base.href.replace(/^http/, 'ws'), { origin: 'https://denied.example.test' });
  assert.match((await once(denied, 'error'))[0].message, /403/);

  const first = peer(origin), second = peer(origin), outsider = peer(origin);
  await Promise.all([first, second, outsider].map(p => once(p.socket, 'open')));
  send(first, { type: 'create' });
  const room = await receive(first, m => m.type === 'room-update');
  assert.match(room.roomId, /^[A-Z0-9]{6}$/i);
  assert.equal(room.clientCount, 1);
  send(second, { type: 'join', roomId: room.roomId });
  await receive(second, m => m.type === 'room-update' && m.clientCount === 2);
  await receive(first, m => m.type === 'room-update' && m.clientCount === 2);
  send(outsider, { type: 'create' });
  const otherRoom = await receive(outsider, m => m.type === 'room-update');
  assert.notEqual(otherRoom.roomId, room.roomId);
  send(first, { type: 'clipboard', content: 'smoke clipboard', contentType: 'text' });
  assert.equal((await receive(second, m => m.type === 'clipboard')).content, 'smoke clipboard');

  const fileId = 'smoke-file';
  const fileSize = 6;
  send(first, { type: 'file-start', fileId, fileSize, fileName: 'smoke.txt', fileType: 'text/plain', totalChunks: 2 });
  await receive(second, m => m.type === 'file-start' && m.fileId === fileId);
  const chunks = ['one', 'two'].map(value => Buffer.from(value).toString('base64'));
  for (const [chunkIndex, chunk] of chunks.entries()) {
    send(first, { type: 'file-chunk', fileId, chunkIndex, totalChunks: chunks.length, chunk });
    const relayed = await receive(second, m => m.type === 'file-chunk' && m.fileId === fileId);
    assert.equal(relayed.chunkIndex, chunkIndex);
    assert.equal(relayed.chunk, chunk);
  }
  const binaryId = 'smoke-binary';
  const id = Buffer.from(binaryId);
  const bytes = Buffer.from('binary payload');
  const frame = Buffer.alloc(2 + id.length + 8 + bytes.length);
  frame.writeUInt16BE(id.length);
  id.copy(frame, 2);
  frame.writeUInt32BE(0, 2 + id.length);
  frame.writeUInt32BE(1, 6 + id.length);
  bytes.copy(frame, 10 + id.length);
  send(first, { type: 'file-start', fileId: binaryId, fileSize: bytes.length, fileName: 'binary.txt', totalChunks: 1 });
  await receive(second, m => m.type === 'file-start' && m.fileId === binaryId);
  first.socket.send(frame);
  assert.deepEqual(await receive(second, Buffer.isBuffer), frame);

  send(second, { type: 'leave' });
  await receive(first, m => m.type === 'room-update' && m.clientCount === 1);
  assert.equal(outsider.messages.length, 0, 'Clipboard and files stayed within their room');
}
const deadline = setTimeout(() => { console.error('Smoke test timed out'); process.exit(1); }, 20000);
main().then(() => console.log('HTTP, WebSocket origin, room isolation, and two-chunk file relay passed'))
  .catch(error => { console.error(error); process.exitCode = 1; })
  .finally(() => { clearTimeout(deadline); sockets.forEach(socket => socket.terminate()); });
