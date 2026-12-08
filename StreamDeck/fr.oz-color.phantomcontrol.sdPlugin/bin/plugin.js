// Phantom Control Stream Deck plugin. Plain Node 24, no packages: Stream Deck over its WebSocket,
// the app over its local HTTP remote (localhost needs no token; see Sources/PhantomApp/RemoteControl.swift).
const APP = 'http://127.0.0.1:8989';
const COMMAND = 'fr.oz-color.phantomcontrol.command', JOG = 'fr.oz-color.phantomcontrol.jog';

// key value -> [title, remote path]; 'playpause' picks /play or /pause from the app's state
const COMMANDS = {
  playpause: ['Play', null],
  markin: ['Mark\nIn', '/markin'],
  markout: ['Mark\nOut', '/markout'],
  addrange: ['Add\nRange', '/addrange'],
  rangesmac: ['Ranges\n→ Mac', '/rangesmac'],
  rangesmag: ['Ranges\n→ Mag', '/rangesmag'],
  back1: ['◀ 1', '/step/-1'],
  fwd1: ['1 ▶', '/step/1'],
  back10: ['◀◀ 10', '/step/-10'],
  fwd10: ['10 ▶▶', '/step/10'],
  resetinout: ['Clear\nIn/Out', '/resetinout'],
  shuttlej: ['◀ J', '/shuttle/j'],
  shuttlek: ['■ K', '/shuttle/k'],
  shuttlel: ['L ▶', '/shuttle/l'],
  moderange: ['Play\nIn→Out', '/playmode/range'],
  modeall: ['Play All\nRanges', '/playmode/all'],
  modeclip: ['Play\nClip', '/playmode/clip'],
  trigger: ['Trigger', '/trigger'],
  live: ['Live', '/live'],
  clearram: ['Erase\nRAM', null],
  delcine: ['Erase\nCine', null],
  confirm: ['Confirm', '/confirm'],
};
// Held 1.5 s, these arm an erase on the Mac (/arm/...); Confirm then does it. A short
// Trigger press triggers on release (or on press when the app says triggerOnPress).
const HOLD = { trigger: 'eraseretrig', clearram: 'clearram', delcine: 'delcine' };
const HOLD_MS = 1500;
const holds = new Map(); // context -> { timer, ticker, armed }

const arg = (name) => process.argv[process.argv.indexOf(name) + 1];
const sd = new WebSocket(`ws://127.0.0.1:${arg('-port')}`);
const send = (msg) => { if (sd.readyState === WebSocket.OPEN) sd.send(JSON.stringify(msg)); };
const contexts = new Map(); // context -> { action, settings }
let status = null;          // last /status from the app, null when it isn't running

sd.onopen = () => send({ event: arg('-registerEvent'), uuid: arg('-pluginUUID') });
sd.onclose = () => process.exit(0);
sd.onmessage = (m) => {
  let e;
  try { e = JSON.parse(m.data); } catch { return; }
  const { event, action, context } = e;
  const payload = e.payload || {};
  switch (event) {
    case 'willAppear':
    case 'didReceiveSettings':
      contexts.set(context, { action, settings: payload.settings || {} });
      draw(context);
      break;
    case 'willDisappear': contexts.delete(context); break;
    case 'keyDown': press(context); break;
    case 'keyUp': release(context); break;
    case 'dialRotate': hit(context, `/step/${payload.ticks || 0}`); break;
    case 'dialDown':
    case 'touchTap': hit(context, playPausePath()); break;
  }
};

const cmdOf = (ctx) => (contexts.get(ctx)?.settings.cmd) || 'playpause';
const playPausePath = () => (status && status.isPlaying ? '/pause' : '/play');

async function hit(ctx, path) {
  try {
    const r = await fetch(APP + path, { signal: AbortSignal.timeout(2000) });
    if (!r.ok) throw new Error(r.status);
    poll();
  } catch {
    send({ event: 'showAlert', context: ctx }); // app not running, or the remote refused
  }
}

function press(ctx) {
  const c = cmdOf(ctx);
  if (HOLD[c]) {
    if (c === 'trigger' && status?.triggerOnPress) hit(ctx, '/trigger');
    else if (status?.armed) hit(ctx, '/disarm'); // a new press cancels a pending erase, like any key
    const h = { armed: false, step: 0 };
    h.ticker = setInterval(() => {   // fill the key while held: ▮▯▯▯ → ▮▮▮▮
      h.step = Math.min(4, h.step + 1);
      send({ event: 'setTitle', context: ctx, payload: { title: '▮'.repeat(h.step) + '▯'.repeat(4 - h.step) } });
    }, HOLD_MS / 4);
    h.timer = setTimeout(() => { h.armed = true; clearInterval(h.ticker); hit(ctx, `/arm/${HOLD[c]}`); }, HOLD_MS);
    holds.set(ctx, h);
    return;
  }
  hit(ctx, c === 'playpause' ? playPausePath() : (COMMANDS[c] || COMMANDS.playpause)[1]);
}

function release(ctx) {
  const h = holds.get(ctx);
  if (!h) return;
  holds.delete(ctx);
  clearTimeout(h.timer); clearInterval(h.ticker);
  if (cmdOf(ctx) === 'trigger' && !h.armed && !status?.triggerOnPress) hit(ctx, '/trigger');
  draw(ctx);
}

let blink = false;

/// Key title and state, or the jog dial's touch strip, from the last status.
function draw(ctx) {
  const c = contexts.get(ctx);
  if (!c) return;
  if (c.action === JOG) {
    const value = status ? `${status.playFrame}` : 'offline';
    send({ event: 'setFeedback', context: ctx, payload: { title: 'Phantom', value } });
    return;
  }
  const cmd = cmdOf(ctx);
  let title = (COMMANDS[cmd] || COMMANDS.playpause)[0];
  if (cmd === 'playpause' && status?.isPlaying) title = 'Pause';
  if (cmd === 'addrange' && status?.ranges?.length) title += ` (${status.ranges.length})`;
  if (holds.has(ctx)) return; // the hold fill owns the title
  if (cmd === 'confirm' && status?.armed) title = status.armedLabel || 'Confirm?';
  const MODES = { moderange: 'In→Out', modeall: 'All Ranges', modeclip: 'Whole Clip' };
  const on = (cmd === 'playpause' && status?.isPlaying) || (MODES[cmd] && status?.playMode === MODES[cmd])
    || (cmd === 'confirm' && status?.armed && blink);
  send({ event: 'setTitle', context: ctx, payload: { title } });
  send({ event: 'setState', context: ctx, payload: { state: on ? 1 : 0 } });
}

async function poll() {
  if (contexts.size === 0) return;
  try {
    const r = await fetch(APP + '/status', { signal: AbortSignal.timeout(1500) });
    status = r.ok ? await r.json() : null;
  } catch {
    status = null;
  }
  blink = !blink;
  for (const ctx of contexts.keys()) draw(ctx);
}
// Poll faster while an erase is armed, so Confirm blinks and the 5 s window shows.
let tick = 0;
setInterval(() => { tick++; if (status?.armed || tick % 2 === 0) poll(); }, 500);
