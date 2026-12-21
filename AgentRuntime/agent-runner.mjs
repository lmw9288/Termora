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
    description: 'Run one command in the current Termora terminal. Read-only probes may run automatically. Other commands require one-time user approval or prior authorization for this AI conversation.',
    parameters: z.object({ command: z.string().min(1).max(2000) }),
    execute: async ({ command }) => requestHostCommand(command),
  });

  const executionPolicy = request.allowsAutomaticCommands
    ? 'The user authorized this AI conversation to execute up to 12 shell commands automatically. Do not ask for confirmation before each command. Keep to one command per tool call and explain consequential changes briefly.'
    : 'Read-only probes may run automatically. For commands that modify or delete data, present the exact command and let the user choose one-time execution or conversation-level authorization.';
  const agent = new Agent({
    name: 'Termora Terminal Agent',
    model: request.model,
    instructions: [
      'You are Termora’s terminal agent. Reply concisely in Chinese unless the user uses another language.',
      'Use inspect_terminal_context when terminal state or recent output matters.',
      'Use execute_terminal_command only when a command is useful to achieve the user’s stated goal.',
      'An ordinary question or read-only investigation only authorizes read-only commands. Conversation-level automatic operation is not permission to mutate data unless the current user message directly requests an operation.',
      'Never infer cleanup, truncation, pruning, vacuuming, overwriting, configuration changes, or service restarts from a request to inspect or explain. High-impact commands must be shown for explicit approval and must not be retried in an equivalent form.',
      'Each tool call accepts one command. Do not combine commands to bypass approval.',
      executionPolicy,
      'Interactive programs and commands that start another remote shell must be presented for manual execution.',
      'If the host denies a command, explain why and do not retry it. Do not repeat a command that already ran.',
      'Never claim a command ran unless the tool result confirms it.',
    ].join('\n'),
    tools: [inspectTerminal, executeTerminalCommand],
    modelSettings: { toolChoice: 'auto', parallelToolCalls: false },
  });

  // Allow enough model/tool cycles for the host's 12-command conversation cap,
  // plus a final response after the last tool result.
  const result = await runner.run(agent, request.input, { maxTurns: 16 });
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
