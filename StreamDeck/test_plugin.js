// End-to-end check of the Stream Deck plugin without Stream Deck: stands in for Stream Deck's
// WebSocket, presses keys, and checks the app's /status. Needs Phantom Control running and
// connected to a camera (the Demo camera works). Run: node StreamDeck/test_plugin.js
const assert = require('node:assert');
const path = require('node:path');

const sent = [];
let sock;
globalThis.WebSocket = class {
  static OPEN = 1;
  constructor() { this.readyState = 1; sock = this; setTimeout(() => this.onopen?.(), 0); }
  send(s) { sent.push(JSON.parse(s)); }
};
process.argv.push('-port', '0', '-pluginUUID', 'test', '-registerEvent', 'registerPlugin');
require(path.join(__dirname, 'fr.oz-color.phantomcontrol.sdPlugin/bin/plugin.js'));

const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const sd = (event, context, action, payload = {}) => sock.onmessage({ data: JSON.stringify({ event, context, action, payload }) });
const status = async () => (await fetch('http://127.0.0.1:8989/status')).json();
const CMD = 'fr.oz-color.phantomcontrol.command';
const key = (cmd) => { sd('willAppear', cmd, CMD, { settings: { cmd } }); return () => sd('keyDown', cmd, CMD); };

(async () => {
  await wait(50);
  assert.equal(sent[0].event, 'registerPlugin');
  // the erase check below empties RAM, so record a clip first when there is none
  if (!(await status()).cines.some((c) => c.state === 'stored')) {
    await fetch('http://127.0.0.1:8989/capture'); await wait(2000);
    await fetch('http://127.0.0.1:8989/trigger'); await wait(4000);
  }
  await fetch('http://127.0.0.1:8989/selectcine/1'); await wait(2000);
  const before = (await status()).ranges.length;

  // step to a frame, mark in, step, mark out, add a range: all through plugin keys
  const fwd10 = key('fwd10'), markin = key('markin'), markout = key('markout'), add = key('addrange');
  const start = (await status()).playFrame;
  fwd10(); await wait(400);
  markin(); await wait(300);
  fwd10(); await wait(400);
  markout(); await wait(300);
  add(); await wait(300);
  const s = await status();
  assert.equal(s.ranges.length, before + 1, 'Add Range key added a range');
  const r = s.ranges[s.ranges.length - 1];
  assert.equal(r.out - r.in, 10, `range is 10 frames apart (got ${r.in}..${r.out}, start ${start})`);

  // the key title shows the range count after a poll
  await wait(1200);
  const title = sent.filter((m) => m.event === 'setTitle' && m.context === 'addrange').pop();
  assert.match(title.payload.title, new RegExp(`\\(${before + 1}\\)`));

  // play/pause toggles and the key goes to its "on" state
  const pp = key('playpause');
  pp(); await wait(1500);
  assert.equal((await status()).isPlaying, true, 'Play key started playback');
  assert.ok(sent.some((m) => m.event === 'setState' && m.context === 'playpause' && m.payload.state === 1));
  pp(); await wait(800);
  assert.equal((await status()).isPlaying, false, 'second press paused');

  // erase keys: a short press does nothing, a 1.5 s hold arms, Confirm erases
  const up = (cmd) => sd('keyUp', cmd, CMD);
  const clr = key('clearram'), ok = key('confirm');
  clr(); await wait(300); up('clearram'); await wait(400);
  assert.equal((await status()).armed, '', 'short press on Clear RAM does not arm');
  clr(); await wait(1700); up('clearram'); await wait(300);
  assert.equal((await status()).armed, 'clearram', 'held Clear RAM arms');
  await wait(700);
  assert.ok(sent.some((m) => m.event === 'setTitle' && m.context === 'confirm' && /Erase/.test(m.payload.title)),
            'Confirm key shows what it will erase');
  ok(); up('confirm'); await wait(1500);
  const after = await status();
  assert.equal(after.armed, '', 'Confirm disarms');
  assert.ok(!after.cines.some((c) => c.state === 'stored'), 'Confirm erased RAM');

  console.log('plugin ok:', r);
  process.exit(0);
})().catch((e) => { console.error(e); process.exit(1); });
