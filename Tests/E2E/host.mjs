// Plays Claude Desktop: a stream-json host that shows a card for each permission request and may answer it.
import { spawn } from 'node:child_process';

/**
 * @param {object} o
 * @param {string} o.prompt
 * @param {string} o.cwd
 * @param {object} o.env          the whole environment, nothing is inherited
 * @param {string} o.sessionId
 * @param {'allow'|'deny'} [o.card]  answer on the card; leave out for a card nobody touches
 * @param {number} [o.cardDelay]  ms between the card appearing and that answer
 * @param {boolean} [o.attended]  false = plain `claude -p` with no host to ask
 */
export function startHost({ prompt, cwd, env, sessionId, card, cardDelay = 0, attended = true }) {
  const flags = attended
    ? ['--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--permission-prompt-tool', 'stdio']
    : ['--output-format', 'stream-json', '--verbose'];
  const started = Date.now();
  const child = spawn('claude', ['-p', '--model', 'haiku', '--session-id', sessionId, '--permission-mode', 'default',
    '--strict-mcp-config', ...flags, ...(attended ? [] : [prompt])], { cwd, env });

  const run = { events: [], stderr: '', cardAnsweredAt: null };
  let gotResult;
  run.result = new Promise((resolve) => { gotResult = resolve; });
  const send = (message) => child.stdin.write(JSON.stringify(message) + '\n');
  if (attended) send({ type: 'user', message: { role: 'user', content: prompt } });
  else child.stdin.end();

  const timers = new Map();
  let buffer = '';
  child.stdout.on('data', (data) => {
    buffer += data;
    const lines = buffer.split('\n');
    buffer = lines.pop();
    for (const line of lines.filter(Boolean)) {
      const message = JSON.parse(line);
      run.events.push({ at: Date.now(), ...message });
      if (message.type === 'control_request' && card) {
        const response = card === 'deny'
          ? { behavior: 'deny', message: 'Denied on the card' }
          : { behavior: 'allow', updatedInput: message.request.input };
        timers.set(message.request_id, setTimeout(() => {
          run.cardAnsweredAt = Date.now();
          send({ type: 'control_response', response: { subtype: 'success', request_id: message.request_id, response } });
        }, cardDelay));
      }
      if (message.type === 'control_cancel_request') clearTimeout(timers.get(message.request_id));
      if (message.type === 'result') {
        run.resultAfter = Date.now() - started;
        gotResult();
      }
    }
  });
  child.stderr.on('data', (data) => { run.stderr += data; });
  run.exit = new Promise((resolve) => child.on('exit', (code) => { gotResult(); resolve(code); }));
  // Until this is called the session stays open after its result, as it does in Desktop.
  run.end = () => child.stdin.end();
  return run;
}
