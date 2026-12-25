// Fake Anthropic Messages API. The prompt scripts the tool calls, so no model and no login are needed.
//
//   SCRIPT:write <path>      one Write call
//   SCRIPT:write2 <a> <b>    two Write calls in the same message
//   SCRIPT:bash <command>    one Bash call (rest of the line)
//   SCRIPT:ask               one AskUserQuestion with two questions, the second is multi-select
//   SCRIPT:agent <path>      a subagent that does SCRIPT:write <path>
//   SCRIPT:tasks             TaskCreate, TaskCreate, TaskUpdate, one after the other
//
// Usage: node fake-api.mjs [port]     (0 or none = any free port; prints "PORT <n>")
import http from 'node:http';

const write = (path) => ({ name: 'Write', input: { file_path: path, content: 'hi\n' } });

const questions = [
  { question: 'Which color?', header: 'Color', multiSelect: false,
    options: [{ label: 'Red', description: 'r' }, { label: 'Green', description: 'g' }, { label: 'Blue', description: 'b' }] },
  { question: 'Which sizes?', header: 'Size', multiSelect: true,
    options: [{ label: 'Small', description: 's' }, { label: 'Medium', description: 'm' }, { label: 'Large', description: 'l' }] },
];

// Returns the messages Claude should send: each entry is the list of tool calls in one message.
function script(prompt) {
  let m;
  if ((m = prompt.match(/SCRIPT:write2 (\S+) (\S+)/))) return [[write(m[1]), write(m[2])]];
  if ((m = prompt.match(/SCRIPT:write (\S+)/))) return [[write(m[1])]];
  if ((m = prompt.match(/SCRIPT:bash (.+)/))) return [[{ name: 'Bash', input: { command: m[1], description: 'scripted' } }]];
  if (/SCRIPT:ask/.test(prompt)) return [[{ name: 'AskUserQuestion', input: { questions } }]];
  if ((m = prompt.match(/SCRIPT:agent (\S+)/))) {
    return [[{ name: 'Agent', input: { description: 'sub', prompt: 'SCRIPT:write ' + m[1], subagent_type: 'general-purpose', run_in_background: false } }]];
  }
  if (/SCRIPT:tasks/.test(prompt)) {
    return [
      [{ name: 'TaskCreate', input: { subject: 'First task', description: 'one' } }],
      [{ name: 'TaskCreate', input: { subject: 'Second task', description: 'two' } }],
      [{ name: 'TaskUpdate', input: { taskId: '1', status: 'completed' } }],
    ];
  }
  return [];
}

const text = (content) => (typeof content === 'string' ? content
  : (content || []).map((b) => (b.type === 'text' ? b.text : '')).join('\n'));

function reply(body) {
  const results = body.messages
    .flatMap((m) => (Array.isArray(m.content) ? m.content : []))
    .filter((b) => b.type === 'tool_result');
  const assistantTurns = body.messages.filter((m) => m.role === 'assistant').length;
  const prompt = body.messages.filter((m) => m.role === 'user').map((m) => text(m.content)).join('\n');
  const tools = body.tools?.length ? script(prompt)[assistantTurns] : undefined;
  if (tools) {
    const id = () => 'toolu_' + Math.random().toString(36).slice(2, 14);
    return { stop: 'tool_use', blocks: tools.map((t) => ({ type: 'tool_use', id: id(), ...t })) };
  }
  const last = results.at(-1);
  return { stop: 'end_turn', blocks: [{ type: 'text', text: last ? 'RESULT ' + text(last.content) : 'ok' }] };
}

const server = http.createServer(async (req, res) => {
  let raw = '';
  for await (const chunk of req) raw += chunk;
  if (!req.url.startsWith('/v1/messages') || req.url.includes('count_tokens')) {
    res.setHeader('content-type', 'application/json');
    return res.end(JSON.stringify({ input_tokens: 10, data: [] }));
  }
  const body = JSON.parse(raw);
  const { stop, blocks } = reply(body);
  const message = { id: 'msg_' + Date.now(), type: 'message', role: 'assistant', model: body.model, stop_sequence: null };
  if (!body.stream) {
    res.setHeader('content-type', 'application/json');
    return res.end(JSON.stringify({ ...message, content: blocks, stop_reason: stop, usage: { input_tokens: 10, output_tokens: 5 } }));
  }
  res.setHeader('content-type', 'text/event-stream');
  const event = (type, data) => res.write(`event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`);
  event('message_start', { message: { ...message, content: [], stop_reason: null, usage: { input_tokens: 10, output_tokens: 1 } } });
  blocks.forEach((block, index) => {
    const isTool = block.type === 'tool_use';
    event('content_block_start', { index, content_block: isTool ? { ...block, input: {} } : { type: 'text', text: '' } });
    event('content_block_delta', { index, delta: isTool
      ? { type: 'input_json_delta', partial_json: JSON.stringify(block.input) }
      : { type: 'text_delta', text: block.text } });
    event('content_block_stop', { index });
  });
  event('message_delta', { delta: { stop_reason: stop, stop_sequence: null }, usage: { output_tokens: 5 } });
  event('message_stop', {});
  res.end();
});
server.listen(Number(process.argv[2] ?? 0), '127.0.0.1', () => console.log('PORT ' + server.address().port));
