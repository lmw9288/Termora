import { createInterface } from 'node:readline';
import { Agent, OpenAIProvider, Runner, setTracingDisabled, tool } from '@openai/agents';
import { z } from 'zod';

// stdout is a private JSON-lines protocol with the Swift host. Keep SDK diagnostics
// on stderr so they can never corrupt a tool-call or completion message.
const send = (message) => process.stdout.write(`${JSON.stringify(message)}\n`);
console.log = (...values) => console.error(...values);

const pendingToolResults = new Map();
let nextToolCallID = 0;

function requestHostCommand(command) {
  const id = `tool-${++nextToolCallID}`;
  return new Promise((resolve) => {
    pendingToolResults.set(id, resolve);
    send({ type: 'tool_call', id, command });
  });
}

function baseURLForOpenAIProvider(value) {
  const url = new URL(value);
  if (url.pathname.replace(/\/+$/, '').endsWith('/chat/completions')) {
    url.pathname = url.pathname.replace(/\/+$/, '').slice(0, -'/chat/completions'.length) || '/';
  }
  return url.toString().replace(/\/$/, '');
}

async function runAgent(request) {
  if (request.type !== 'start') throw new Error('Invalid Agent runtime request.');
  const provider = new OpenAIProvider({
    apiKey: request.apiKey || 'termora-local',
    baseURL: baseURLForOpenAIProvider(request.baseURL),
    useResponses: false,
  });
  const runner = new Runner({ modelProvider: provider });
  setTracingDisabled(true);

  const inspectTerminal = tool({
    name: 'inspect_terminal_context',
    description: 'Read the current redacted terminal context and recent command output.',
    parameters: z.object({}),
    execute: async () => request.terminalContext,
  });

  const executeTerminalCommand = tool({
    name: 'execute_terminal_command',
    description: 'Run one command in the current Termora terminal. The host will require approval for commands that are not enabled read-only probes.',
    parameters: z.object({ command: z.string().min(1).max(2000) }),
    execute: async ({ command }) => requestHostCommand(command),
  });

  const agent = new Agent({
    name: 'Termora Terminal Agent',
    model: request.model,
    instructions: [
      'You are Termora’s terminal agent. Reply concisely in Chinese unless the user uses another language.',
      'Use inspect_terminal_context when terminal state or recent output matters.',
      'Use execute_terminal_command only when a command is useful to achieve the user’s stated goal.',
      'Each tool call accepts one command. Do not combine commands to bypass approval.',
      'The host decides whether a command runs. If the host denies or requires approval, explain that and provide the proposed command in one fenced sh code block.',
      'Warn clearly before any command that changes or deletes data. Do not repeat a denied or already executed command.',
      'Never claim a command ran unless the tool result confirms it.',
    ].join('\n'),
    tools: [inspectTerminal, executeTerminalCommand],
    modelSettings: { toolChoice: 'auto', parallelToolCalls: false },
  });

  const result = await runner.run(agent, request.input, { maxTurns: 8 });
  send({ type: 'completed', output: result.finalOutput ?? '' });
}

const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
let started = false;
input.on('line', (line) => {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    send({ type: 'error', message: 'Invalid message from Termora.' });
    return;
  }

  if (!started) {
    started = true;
    runAgent(message).catch((error) => {
      send({
        type: 'error',
        message: error instanceof Error ? error.message : String(error),
        statusCode: typeof error?.status === 'number' ? error.status : error?.response?.status,
        errorCode: typeof error?.code === 'string' ? error.code : undefined,
      });
    });
    return;
  }

  if (message.type === 'tool_result' && typeof message.id === 'string') {
    const resolve = pendingToolResults.get(message.id);
    if (resolve) {
      pendingToolResults.delete(message.id);
      resolve(message.result);
    }
  }
});
