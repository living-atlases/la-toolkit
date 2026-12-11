// A terminal of the toolkit as the browser opens it: a websocket to ttyd.
// Usage: node ttyd-client.js TERMINAL EXPECT_REGEX [TEXT_TO_TYPE] [TIMEOUT_S]
// TERMINAL is a ttyd port on localhost, or the websocket address of a terminal
// (ws://localhost:2010/ttyd2011/ws, through the backend). It connects,
// optionally types TEXT_TO_TYPE and a
// newline, and exits 0 as soon as the terminal shows something matching
// EXPECT_REGEX, or 1 with what it showed when the time runs out.
// It runs with the backend's own ws module (NODE_PATH), inside the image.
const WebSocket = require('ws');

// Run as a file, argv[1] is the script; run with node -e (as the scripts here
// do, since it is not in the image), the arguments start at argv[1].
const first = (process.argv[1] || '').endsWith('.js') ? 2 : 1;
const [terminal, expect, type, timeoutS = '60'] = process.argv.slice(first);
const re = new RegExp(expect);
const url = /^\d+$/.test(terminal) ? `ws://localhost:${terminal}/ws` : terminal;
let seen = '';

// ttyd 1.6: the subprotocol is "tty"; the first message is the auth token and
// the size as JSON; then '0' + text is input from the client and output from
// the server ('1' and '2' are the window title and the preferences).
// --check-origin: the Origin has to match the Host.
const ws = new WebSocket(url, ['tty'], {origin: new URL(url).origin.replace(/^ws/, 'http')});

const done = (code, msg) => {
  if (msg) {
    (code === 0 ? console.log : console.error)(msg);
  }
  try {
    ws.close();
  } catch (unused) {
    // closing is best effort
  }
  process.exit(code);
};

const timer = setTimeout(
  () => done(1, `no match for /${expect}/ in ${timeoutS} s; the terminal showed:\n${seen.slice(-2000)}`),
  parseInt(timeoutS, 10) * 1000
);

ws.on('open', () => {
  ws.send(JSON.stringify({AuthToken: '', columns: 160, rows: 50}));
  if (type) {
    // Give the shell or ssh a moment to show its prompt first.
    setTimeout(() => ws.send(`0${type}\r`), 2000);
  }
});

ws.on('message', (data) => {
  const s = data.toString();
  if (s[0] !== '0') {
    return;
  }
  // Plain text for the pattern: no colours, no window titles, no carriage returns.
  seen += s
    .slice(1)
    // eslint-disable-next-line no-control-regex
    .replace(/\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07|\r/g, '');
  if (re.test(seen)) {
    clearTimeout(timer);
    done(0);
  }
});

ws.on('error', (e) => {
  clearTimeout(timer);
  done(1, `websocket to ${url} failed: ${e.message}`);
});

ws.on('close', () => {
  if (!re.test(seen)) {
    clearTimeout(timer);
    done(1, `ttyd closed the terminal before /${expect}/; it showed:\n${seen.slice(-2000)}`);
  }
});
