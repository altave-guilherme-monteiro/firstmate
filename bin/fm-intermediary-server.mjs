#!/usr/bin/env node
import { execFile, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, renameSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";

const ROOT = realpathSync(path.join(path.dirname(fileURLToPath(import.meta.url)), ".."));
const HOME = realpathSync(process.env.FM_HOME || ROOT);
const PAGE_LENGTH = 30000;
const LONGEST_LIST = 300;
const LARGEST_IMAGE = 3_500_000;
const LONGEST_RUN_MS = 300_000;
const LONGEST_OUTPUT = 20_000_000;
const LAST_OUTPUT = "state/.intermediary-output.txt";
const SCRUM_MASTER = /(?:^|-)scrum-master$/;
const SECRET_NAME = /^\.env|token|credential|secret/i;
const IMAGES = { ".gif": "image/gif", ".jpeg": "image/jpeg", ".jpg": "image/jpeg", ".png": "image/png", ".webp": "image/webp" };

class Refusal extends Error {}

const field = {
  name: (description) => ({ type: "string", pattern: "^[A-Za-z0-9][A-Za-z0-9_-]{0,99}$", description }),
  text: (description) => ({ type: "string", pattern: "\\S", maxLength: 20000, description }),
  line: (description) => ({ type: "string", pattern: "^[^\\n\\t]*[^\\s][^\\n\\t]*$", maxLength: 300, description }),
  number: (description) => ({ type: "integer", minimum: 0, maximum: 1_000_000_000, description }),
  choice: (values, description) => ({ type: "string", enum: values, description }),
  match: (pattern, description) => ({ type: "string", pattern, maxLength: 300, description }),
};
const PAGE = field.number("The page, from 1. The answer says when there is a next page.");
const AGENT = field.name("The id of a registered agent.");
const ITEM = field.match("^(?:work|personal)/items/[A-Za-z0-9_][A-Za-z0-9_-]*$", "The key of the item, from the Scrum Master.");
const PLACE = field.name("main for this home, docs for the documents, or the id of an agent.");
const FILE = field.match("^[A-Za-z0-9._@+ -]+(?:/[A-Za-z0-9._@+ -]+)*$", "The path below the place. In a home it starts with data/ or state/.");

const ACTIONS = {
  read_record: {
    description: "Read one record, report, message, or image of this home or of an agent.",
    fields: { place: PLACE, file: FILE, page: PAGE },
    needs: ["place", "file"],
    run: ({ place, file, page }) => readRecord(recordPath(place, file), page),
  },
  list_records: {
    description: "List the files in one folder of records, the newest first.",
    fields: { place: PLACE, folder: FILE },
    needs: ["place", "folder"],
    run: ({ place, folder }) => listRecords(recordPath(place, folder)),
  },
  show_state: {
    description:
      "Show a state: all agents, one agent, the screen of one agent, the held decisions, the work list, one task, the inbox, or the uptime.",
    fields: {
      subject: field.choice(["agents", "agent", "screen", "decisions", "work", "task", "inbox", "uptime"], "What to show."),
      name: field.name("The agent for agent and screen, or the task for task."),
    },
    needs: ["subject"],
    run: showState,
  },
  send_message: {
    description:
      "Send a message to an agent. The first action for each new request of the user is this one, with kind request, to personal-scrum-master or work-scrum-master, with the exact words. A different agent needs the item. Use kind decision for a decision of the user about work that runs.",
    fields: {
      agent: AGENT,
      kind: field.choice(["request", "order", "decision", "message"], "request is new work and goes only to a Scrum Master."),
      item: ITEM,
      text: field.text("The text. For a request or a decision, the exact words of the user."),
      resend_of: field.match("^[0-9a-f]{16}$", "Only to repeat a message whose delivery was not confirmed: its number."),
    },
    needs: ["agent", "kind", "text"],
    run: sendMessage,
  },
  answer_decision: {
    description: "Answer an open question or blocker of an agent, and close it by its key.",
    fields: { agent: AGENT, key: field.name("The key of the open question."), text: field.text("The answer.") },
    needs: ["agent", "key", "text"],
    run: ({ agent, key, text }) => run("fm-send.sh", [registered(agent), "--resolve-key", key, `Answer: ${text}`]),
  },
  record_words: {
    description:
      "Keep the exact words of the user in data/<name>/. The kind handoff replaces the restart note of this session; its name is not used.",
    fields: {
      name: field.name("The folder of the subject."),
      kind: field.choice(["request", "decision", "answer", "handoff"], "What the words are."),
      text: field.text("The words."),
    },
    needs: ["name", "kind", "text"],
    run: recordWords,
  },
  hold_decision: {
    description: "Put one question for the user on the decision list.",
    fields: {
      name: field.name("A new task name for the question."),
      item: ITEM,
      question: field.line("One question."),
      options: { type: "array", minItems: 2, maxItems: 6, items: field.line("One option."), description: "The options." },
      recommendation: { ...field.number("The number of the recommended option, from 1."), minimum: 1, maximum: 6 },
      class: field.choice(["none", "merge", "delete", "credential", "outward", "money"], "The risk."),
      undo_cost: field.choice(["minutes", "hours", "days", "irreversible"], "The time to undo it."),
    },
    needs: ["name", "item", "question", "options", "class", "undo_cost"],
    run: holdDecision,
  },
  close_decision: {
    description:
      "Record the answer of the user to a held question of this home. Give the option when the question has options, else the words.",
    fields: {
      name: field.name("The task of the question."),
      question: field.name("The id of the question. The default is q."),
      option: field.name("The id of the selected option."),
      words: field.text("The exact words of the user."),
      release: { type: "boolean", description: "True when the held task is work that now continues." },
    },
    needs: ["name", "words"],
    run: closeDecision,
  },
  send_merge_word: {
    description: "Pass the word of the user to merge one pull request at one commit to the agent that owns it.",
    fields: {
      agent: AGENT,
      item: ITEM,
      url: field.match("^https://[A-Za-z0-9.-]+(?:/[A-Za-z0-9._-]+)+/(?:pull|pulls|merge_requests)/[0-9]+$", "The full address."),
      commit: field.match("^[0-9a-f]{40}$", "The full commit that the user approved."),
    },
    needs: ["agent", "item", "url", "commit"],
    run: sendMergeWord,
  },
  handle_notifications: {
    description: "Read the waiting notifications. Do this first when a notification arrives.",
    fields: {},
    needs: [],
    run: () => run("fm-wake-drain.sh", []),
  },
  confirm_notifications: {
    description: "Close what is handled, with the exact numbers that handle_notifications or the inbox printed.",
    fields: {
      through: field.number("The number after --ack-through."),
      generation: field.match("^[A-Za-z0-9.]+$", "The text after --recovery-generation."),
      outcomes_through: field.number("The number after mark-processed --through."),
      note: field.name("The id of one handled note of the inbox."),
      reply: field.text("A durable answer to that note."),
    },
    needs: [],
    run: confirmNotifications,
  },
  open_input: {
    description: "Open a waiting operational input. Give only the file name from the line that names it.",
    fields: { file: field.match("^[0-9a-z-]+\\.msg$", "The file name.") },
    needs: ["file"],
    run: ({ file }) => run("fm-operational-input.sh", ["open", path.join(HOME, "state", "operational-inbox", file)]),
  },
  read_start_output: {
    description: "Read the complete saved output of the session start, when the session shows only its first part.",
    fields: { page: PAGE },
    needs: [],
    run: ({ page }) => readRecord(startOutput(), page),
  },
  show_contributions: {
    description: "Show the pending signals of the contributions.",
    fields: {},
    needs: [],
    run: () => run("fm-contributions.sh", ["pending"]),
  },
  show_bearings: {
    description: "Show where all work stands. With board_data, build the board from data in the form fm-bearings-board.v1.",
    fields: { board_data: field.text("The data of the board, as JSON.") },
    needs: [],
    run: showBearings,
  },
  set_away: {
    description: "Enter away mode or quiet mode, end it, or examine again what still blocks the end.",
    fields: {
      mode: field.choice(["away", "quiet", "return", "check"], "What to do."),
      words: field.text("The exact words of the user for the time away."),
    },
    needs: ["mode"],
    run: setAway,
  },
  control_agent: {
    description: "Start, stop, restart, or interrupt a registered lead, because a stopped lead receives nothing.",
    fields: { agent: AGENT, action: field.choice(["start", "stop", "restart", "interrupt"], "What to do.") },
    needs: ["agent", "action"],
    run: controlAgent,
  },
};

function readAgents() {
  const file = path.join(HOME, "data", "secondmates.md");
  const lines = existsSync(file) ? readFileSync(file, "utf8").split("\n") : [];
  return lines.flatMap((line) => {
    const id = line.match(/^- ([A-Za-z0-9][A-Za-z0-9._-]*) - /)?.[1];
    const isRemote = /[(;] ?host: [^;)]+/.test(line);
    return id ? [{ id, home: isRemote ? "" : (line.match(/[(;] ?home: (\/[^;)]+)/)?.[1] ?? "") }] : [];
  });
}

function registered(id) {
  if (!readAgents().some((agent) => agent.id === id)) throw new Refusal(`${id} is not a registered agent`);
  return id;
}

function sessionEnvironment() {
  const [lock, session] = [".lock", ".lock-session"].map((name) => {
    const file = path.join(HOME, "state", name);
    return existsSync(file) ? readFileSync(file, "utf8").split("\n")[0].trim() : "";
  });
  const isThisSession = lock !== "" && lock === process.env.CLAUDE_PID && session !== "";
  return { ...process.env, FM_HOME: HOME, ...(isThisSession ? { CLAUDE_CODE_SESSION_ID: session } : {}) };
}

function run(script, args, settings = {}) {
  return new Promise((resolve) => {
    const options = {
      cwd: ROOT,
      env: { ...sessionEnvironment(), ...settings },
      maxBuffer: LONGEST_OUTPUT,
      timeout: LONGEST_RUN_MS,
    };
    execFile(path.join(ROOT, "bin", script), args, options, (error, stdout, stderr) => {
      const state = error ? `\n[${script} ended with ${error.code ?? error.signal}]` : "";
      resolve({ ...pageOf(saveLong(`${stdout}${stderr}${state}`), 1), isError: Boolean(error) });
    }).stdin.end();
  });
}

function saveLong(text) {
  if (text.length > PAGE_LENGTH) writeFile(path.join(HOME, LAST_OUTPUT), text);
  return text;
}

function pageOf(text, page = 1) {
  const pages = Math.max(1, Math.ceil(text.length / PAGE_LENGTH));
  if (page < 1 || page > pages) throw new Refusal(`the pages are 1 to ${pages}`);
  const part = text.slice((page - 1) * PAGE_LENGTH, page * PAGE_LENGTH);
  const next = pages > page ? `\n[page ${page} of ${pages}; an output of a script is in main, ${LAST_OUTPUT}]` : "";
  return { content: [{ type: "text", text: `${part}${next}` || "(no output)" }] };
}

function writeFile(file, text) {
  mkdirSync(path.dirname(file), { recursive: true });
  if (!isRecordOfHome(path.dirname(file)) || (existsSync(file) && !isRecordOfHome(file))) {
    throw new Refusal("the place is a link to outside the records");
  }
  const draft = `${file}.new.${process.pid}`;
  writeFileSync(draft, text, { mode: 0o600 });
  renameSync(draft, file);
  return file;
}

function isInside(folder, value) {
  return value === folder || value.startsWith(`${folder}${path.sep}`);
}

function isRecordOfHome(value) {
  return ["data", "state"].some((name) => isInside(realpathSync(path.join(HOME, name)), realpathSync(value)));
}

function recordPath(place, file) {
  if (file.split("/").some((part) => /^\.+$/.test(part))) throw new Refusal("the path must have no . or .. part");
  const base = place === "main" ? HOME : place === "docs" ? path.join(ROOT, "docs") : readAgents().find(({ id }) => id === place)?.home;
  if (!base) throw new Refusal(`${place} is not a place on this computer`);
  if (place !== "docs" && !/^(?:data|state)(?:\/|$)/.test(file)) throw new Refusal("the path must start with data/ or state/");
  const target = path.join(base, file);
  if (!existsSync(target)) throw new Refusal(`${file} does not exist`);
  const folders = place === "docs" ? [base] : ["data", "state"].map((name) => path.join(base, name));
  const real = realpathSync(target);
  if (!folders.some((folder) => existsSync(folder) && isInside(realpathSync(folder), real))) {
    throw new Refusal(`${file} is a link to a place outside the records`);
  }
  if (SECRET_NAME.test(path.basename(real))) throw new Refusal("a file with a secret is not a record");
  return real;
}

function readRecord(file, page) {
  const state = statSync(file);
  if (!state.isFile()) throw new Refusal("this is not a file");
  const mimeType = IMAGES[path.extname(file).toLowerCase()];
  if (!mimeType) return pageOf(readFileSync(file, "utf8"), page);
  if (state.size > LARGEST_IMAGE) throw new Refusal("the image is too large");
  return { content: [{ type: "image", data: readFileSync(file).toString("base64"), mimeType }] };
}

function listRecords(folder) {
  if (!statSync(folder).isDirectory()) throw new Refusal("this is not a folder");
  const entries = readdirSync(folder, { withFileTypes: true }).flatMap((entry) => {
    const file = path.join(folder, entry.name);
    if (!existsSync(file)) return [];
    const { mtime, size } = statSync(file);
    return [{ line: `${mtime.toISOString()} ${size} ${entry.name}${entry.isDirectory() ? "/" : ""}`, time: mtime.getTime() }];
  });
  const lines = entries.sort((one, two) => two.time - one.time).map(({ line }) => line);
  const more = lines.length > LONGEST_LIST ? [`[${lines.length - LONGEST_LIST} older entries]`] : [];
  return pageOf([...lines.slice(0, LONGEST_LIST), ...more].join("\n"));
}

function showState({ subject, name }) {
  const needsName = ["agent", "screen", "task"].includes(subject);
  if (needsName !== (name !== undefined)) throw new Refusal(needsName ? `${subject} needs a name` : `${subject} takes no name`);
  if (subject === "screen" && !existsSync(path.join(HOME, "state", `${name}.meta`))) throw new Refusal(`${name} has no record as an agent`);
  const [script, ...args] = {
    agent: ["fm-crew-state.sh", name],
    agents: ["fm-fleet-view.sh"],
    decisions: ["fm-captain-hold.sh", "list", "--json"],
    inbox: ["fm-inbox.sh", "list"],
    screen: ["fm-peek.sh", name],
    task: ["fm-tasks-axi.sh", "show", name, "--full"],
    uptime: ["fm-uptime.sh", "show"],
    work: ["fm-tasks-axi.sh", "list"],
  }[subject];
  return run(script, args);
}

function sendMessage({ agent, kind, item, text, resend_of: number }) {
  const isScrumMaster = SCRUM_MASTER.test(registered(agent));
  if (kind === "request" && !isScrumMaster) throw new Refusal("a request goes first to the Scrum Master of its side");
  if (!isScrumMaster && !item) {
    throw new Refusal("a message to this agent needs the item. New work goes first to the Scrum Master of its side, who makes the item");
  }
  const title = { decision: "Decision of the user", message: "Message", order: "Order", request: "Request of the user" }[kind];
  const settings = number ? { FM_PENDING_REPLY_EXISTING_CORR: number } : {};
  return run("fm-send.sh", [agent, `${title}${item ? `, item ${item}` : ""}: ${text}`], settings);
}

function recordWords({ name, kind, text }) {
  if (kind === "handoff") return pageOf(`written: ${writeFile(path.join(HOME, "data", "handoff.md"), `${text}\n`)}`);
  const file = path.join(HOME, "data", name, `${kind}.md`);
  const before = existsSync(file) && isRecordOfHome(file) ?`${readFileSync(file, "utf8").trimEnd()}\n\n` : "";
  return pageOf(`written: ${writeFile(file, `${before}## ${new Date().toISOString()}\n\n${text}\n`)}`);
}

function holdDecision({ name, item, question, options, recommendation, class: risk, undo_cost: undoCost }) {
  if (recommendation > options.length) throw new Refusal("the recommended option does not exist");
  const ids = options.map((_, index) => String.fromCharCode("a".charCodeAt(0) + index));
  const spec = {
    kind: "question",
    questions: [
      {
        id: "q",
        text: question,
        options: options.map((label, index) => ({ id: ids[index], label })),
        ...(recommendation ? { recommendation: ids[recommendation - 1] } : {}),
        class: risk,
        undo_cost: undoCost,
        context: `Item: ${item}`,
      },
    ],
  };
  const file = writeFile(path.join(HOME, "data", name, "spec.json"), JSON.stringify(spec));
  return run("fm-captain-hold.sh", ["hold", name, "--spec", file]);
}

function labelOf(name, question, option) {
  const list = spawnSync(path.join(ROOT, "bin", "fm-captain-hold.sh"), ["list", "--json"], {
    cwd: ROOT,
    env: sessionEnvironment(),
    encoding: "utf8",
    maxBuffer: LONGEST_OUTPUT,
    timeout: LONGEST_RUN_MS,
  });
  if (list.status !== 0) throw new Refusal("the recorded question cannot be read, so the answer is not recorded");
  const recorded = JSON.parse(list.stdout).items.find((item) => item.task === name && item.question_id === question);
  return recorded?.options.find(({ id }) => id === option)?.label;
}

function closeDecision({ name, question = "q", option, words, release }) {
  if (option) {
    const addsNothing = [option, labelOf(name, question, option)].includes(words.trim());
    return run("fm-captain-hold.sh", ["decide", name, question, "--option", option, ...(addsNothing ? [] : ["--note", words])]);
  }
  const file = writeFile(path.join(HOME, "data", name, "last-answer.txt"), `${words}\n`);
  return run("fm-captain-hold.sh", ["answer", name, "--decision-file", file, ...(release ? ["--release"] : [])]);
}

function sendMergeWord({ agent, item, url, commit }) {
  registered(agent);
  recordWords({ name: item.split("/")[2], kind: "decision", text: `Merge ${url}\nCommit: ${commit}` });
  const text = `Merge word of the user, item ${item}. The recorded answer is exactly this line:\nMerge ${url}\nCommit: ${commit}. Do not merge a different commit.`;
  return run("fm-send.sh", [agent, text]);
}

async function confirmNotifications({ through, generation, outcomes_through: outcomes, note, reply }) {
  if ((through === undefined) !== (generation === undefined)) throw new Refusal("through and generation go together");
  if (reply && !note) throw new Refusal("a reply needs the note");
  const steps = [
    ...(outcomes === undefined ? [] : [["fm-branch-outcome.sh", ["mark-processed", "--through", String(outcomes)]]]),
    ...(reply ? [["fm-inbox.sh", ["reply", "--", note, reply]]] : []),
    ...(note ? [["fm-inbox.sh", ["drain", "--ack", note]]] : []),
    ...(through === undefined ? [] : [["fm-wake-drain.sh", ["--ack-through", String(through), "--recovery-generation", generation]]]),
  ];
  if (steps.length === 0) throw new Refusal("give the number that was printed");
  return runAll(steps);
}

async function runAll(steps) {
  const results = [];
  for (const [script, args, settings] of steps) {
    results.push(await run(script, args, settings));
    if (results.at(-1).isError) break;
  }
  return { content: results.flatMap(({ content }) => content), isError: results.at(-1).isError };
}

function startOutput() {
  const settings = process.env.CLAUDE_CONFIG_DIR || path.join(homedir(), ".claude");
  const project = path.join(settings, "projects", ROOT.replaceAll(/[^A-Za-z0-9]/g, "-"));
  const sessions = existsSync(project) ? readdirSync(project) : [];
  const files = sessions.flatMap((session) => {
    const folder = path.join(project, session, "tool-results");
    const names = existsSync(folder) ? readdirSync(folder) : [];
    return names.filter((name) => /^hook-.*\.txt$/.test(name)).map((name) => path.join(folder, name));
  });
  const [newest] = files
    .filter((file) => readFileSync(file, "utf8").includes("SESSION START"))
    .sort((one, two) => statSync(two).mtimeMs - statSync(one).mtimeMs);
  if (!newest) throw new Refusal("no saved start output exists");
  return newest;
}

function showBearings({ board_data: data }) {
  if (!data) return run("fm-bearings-snapshot.sh", []);
  const file = writeFile(path.join(HOME, "data", "bearings", "board-data.json"), data);
  return run("fm-bearings-board.sh", ["build", file]);
}

async function setAway({ mode, words }) {
  if (mode === "return" || mode === "check") return run("fm-afk-return.sh", mode === "check" ? ["check"] : []);
  if (mode === "quiet" && !(await run("fm-afk-launch.sh", ["quiet-check"])).isError) {
    return pageOf("Quiet mode needs nothing here. Routine notifications already stay away.");
  }
  const needsDaemon = mode === "quiet" || existsSync(path.join(HOME, "config", "supervision-host-off"));
  const file = words ? writeFile(path.join(HOME, "data", "away", "words.txt"), words) : "";
  const settings = mode === "quiet" ? { FM_AFK_MODE: "quiet" } : {};
  return runAll([
    ["fm-afk-launch.sh", ["enter", ...(file ? ["--words-file", file] : [])], settings],
    ...(needsDaemon ? [["fm-afk-launch.sh", ["start"], settings]] : []),
  ]);
}

function controlAgent({ agent, action }) {
  registered(agent);
  if (action === "start") return run("fm-spawn.sh", [agent, "--secondmate"]);
  return run("fm-control.sh", [agent, { interrupt: "interrupt", restart: "relaunch", stop: "exit" }[action]]);
}

function problemOf(name, value, rule) {
  const isList = rule.type === "array";
  const isRightType = isList ? Array.isArray(value) : rule.type === "integer" ? Number.isInteger(value) : typeof value === rule.type;
  if (!isRightType) return `${name} must be ${rule.type}`;
  if (isList) {
    const isRightLength = value.length >= rule.minItems && value.length <= rule.maxItems;
    return isRightLength ? value.map((entry) => problemOf(name, entry, rule.items)).find(Boolean) : `${name} has a wrong length`;
  }
  if (rule.enum && !rule.enum.includes(value)) return `${name} must be one of: ${rule.enum.join(", ")}`;
  if (typeof value === "number") return value < rule.minimum || value > rule.maximum ? `${name} is out of range` : undefined;
  if (typeof value !== "string") return undefined;
  if (/[^\P{Cc}\n\t]/u.test(value)) return `${name} has a control character`;
  if (rule.maxLength && value.length > rule.maxLength) return `${name} is too long`;
  return rule.pattern && !new RegExp(rule.pattern, "u").test(value) ? `${name} has a wrong form` : undefined;
}

function checkFields({ fields, needs }, values) {
  const unknown = Object.keys(values).find((name) => !Object.hasOwn(fields, name));
  if (unknown) throw new Refusal(`${unknown} is not a field of this action`);
  const missing = needs.find((name) => values[name] === undefined);
  if (missing) throw new Refusal(`${missing} is necessary`);
  const problem = Object.entries(values).map(([name, value]) => problemOf(name, value, fields[name])).find(Boolean);
  if (problem) throw new Refusal(problem);
}

function isActive() {
  return spawnSync(path.join(ROOT, "bin", "fm-intermediary-pretool-check.sh"), ["--is-active"], {
    env: { ...process.env, FM_HOME: HOME },
  }).status === 0;
}

function toolList() {
  if (!isActive()) return [];
  return Object.entries(ACTIONS).map(([name, { description, fields, needs }]) => ({
    name,
    description,
    inputSchema: { type: "object", properties: fields, required: needs, additionalProperties: false },
    _meta: { "anthropic/alwaysLoad": true },
  }));
}

async function callTool({ name, arguments: values = {} }) {
  try {
    if (!isActive() || !Object.hasOwn(ACTIONS, name)) throw new Refusal(`${name} is not an action`);
    checkFields(ACTIONS[name], values);
    return await ACTIONS[name].run(values);
  } catch (error) {
    if (!(error instanceof Refusal)) process.stderr.write(`${name}: ${error.stack}\n`);
    return { content: [{ type: "text", text: `Refused: ${error.message}.` }], isError: true };
  }
}

async function answer({ method, params }) {
  if (method === "initialize") {
    const serverInfo = { name: "intermediary", version: "1.0.0" };
    return { protocolVersion: params.protocolVersion, capabilities: { tools: {} }, serverInfo };
  }
  if (method === "ping") return {};
  if (method === "tools/list") return { tools: toolList() };
  if (method === "tools/call") return callTool(params);
  return undefined;
}

createInterface({ input: process.stdin }).on("line", async (line) => {
  const request = JSON.parse(line);
  if (request.id === undefined) return;
  const result = await answer(request);
  const body = result ? { result } : { error: { code: -32601, message: "Method not found" } };
  process.stdout.write(`${JSON.stringify({ jsonrpc: "2.0", id: request.id, ...body })}\n`);
});
