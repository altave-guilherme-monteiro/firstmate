#!/usr/bin/env node
import { existsSync, readFileSync, realpathSync } from "node:fs";
import path from "node:path";
import { Lexer, splitProgram } from "./fm-arm-command-policy.mjs";

const ANSWER_TOOLS = new Set(["AskUserQuestion"]);
const SKILLS = new Set([
  "afk",
  "ahoy",
  "away-quiet-supervision",
  "bearings",
  "captain-hold-lifecycle",
  "quiet",
  "session-start-recovery",
]);
const READ_COMMANDS = new Set(["cat", "head", "tail", "ls", "wc", "grep"]);
const TEXT_COMMANDS = new Set(["date", "echo", "true"]);
const GREP_OPTION = /^-(?:[EFHchilnoqvwx]+|[ABCm]?[0-9]+)$/;
const SEPARATORS = new Set([";", "&&", "||", "|", "newline"]);
const RECORD_FILE = /^data\/(?:handoff\.md|[A-Za-z0-9][A-Za-z0-9._-]*\/(?:request|decision|answer)\.md)$/;
const ITEM_KEY = /(?:^|[^A-Za-z0-9_/-])(?:work|personal)\/items\/[A-Za-z0-9_][A-Za-z0-9_-]*/;
const SCRUM_MASTER = /(?:^|-)scrum-master$/;
const SECRET_NAME = /^\.env|token|credential|secret/i;
const SETTING = /^[A-Za-z_][A-Za-z0-9_]*=/;
const CORRELATION = "FM_PENDING_REPLY_EXISTING_CORR";

const anyUse = () => "";
const onlyFirst = (...names) => (args) =>
  names.includes(args[0]) ? "" : `only these forms are permitted: ${names.join(", ")}`;

const SCRIPTS = {
  "fm-afk-contract.sh": anyUse,
  "fm-afk-launch.sh": anyUse,
  "fm-afk-return.sh": anyUse,
  "fm-afk-start.sh": anyUse,
  "fm-bearings-snapshot.sh": anyUse,
  "fm-branch-outcome.sh": anyUse,
  "fm-branch-report.sh": anyUse,
  "fm-captain-hold.sh": anyUse,
  "fm-control.sh": leadControl,
  "fm-crew-state.sh": anyUse,
  "fm-fleet-snapshot.sh": anyUse,
  "fm-fleet-view.sh": anyUse,
  "fm-inbox.sh": anyUse,
  "fm-peek.sh": anyUse,
  "fm-send.sh": message,
  "fm-session-start.sh": anyUse,
  "fm-spawn.sh": leadStart,
  "fm-startup-network.sh": onlyFirst("report"),
  "fm-supervision-instructions.sh": anyUse,
  "fm-tasks-axi.sh": onlyFirst("list", "show"),
  "fm-uptime.sh": onlyFirst("show"),
  "fm-wake-drain.sh": anyUse,
  "fm-watch-arm.sh": anyUse,
};

function realPath(value) {
  let head = path.resolve(value);
  const tail = [];
  while (!existsSync(head) && path.dirname(head) !== head) {
    tail.unshift(path.basename(head));
    head = path.dirname(head);
  }
  return path.join(realpathSync(head), ...tail);
}

function isInside(folder, value) {
  return value === folder || value.startsWith(`${folder}${path.sep}`);
}

function readLeads(home) {
  const file = path.join(home, "data", "secondmates.md");
  const lines = existsSync(file) ? readFileSync(file, "utf8").split("\n") : [];
  return lines.flatMap((line) => {
    const id = line.match(/^- ([A-Za-z0-9][A-Za-z0-9._-]*) - /)?.[1];
    const isRemote = /[(;] ?host: [^;)]+/.test(line);
    const folder = isRemote ? "" : line.match(/[(;] ?home: (\/[^;)]+)/)?.[1];
    return id ? [{ id, home: folder ?? "" }] : [];
  });
}

function mayRead(context, value) {
  const target = realPath(path.resolve(context.cwd, value));
  if (SECRET_NAME.test(path.basename(target))) return false;
  if (target === path.join(context.root, "AGENTS.md")) return true;
  const own = [path.join(context.home, "data"), path.join(context.home, "state"), path.join(context.root, "docs")];
  const others = context.leads
    .filter((lead) => lead.home)
    .flatMap((lead) => [path.join(lead.home, "data"), path.join(lead.home, "state")]);
  return [...own, ...others].some((folder) => existsSync(folder) && isInside(realPath(folder), target));
}

function isRecord(context, value) {
  const target = realPath(path.resolve(context.cwd, value));
  return isInside(context.home, target) && RECORD_FILE.test(path.relative(context.home, target));
}

function message(args, context) {
  const [target, ...rest] = args;
  if (!context.leads.some((lead) => lead.id === target)) return `${target ?? "nothing"} is not a registered agent`;
  if (rest.includes("--key")) return "a key is not a message";
  if (SCRUM_MASTER.test(target) || rest.includes("--resolve-key") || context.isRepeat) return "";
  return ITEM_KEY.test(rest.join(" "))
    ? ""
    : "a message to this agent needs the key of an item, work/items/<name> or personal/items/<name>. New work goes first to the Scrum Master of its side, who makes the item";
}

function leadControl(args, context) {
  const [target, action, ...rest] = args;
  const isLead = context.leads.some((lead) => lead.id === target);
  return isLead && ["interrupt", "exit", "relaunch"].includes(action) && rest.length === 0
    ? ""
    : "only interrupt, exit, and relaunch of a registered lead are permitted";
}

function leadStart(args, context) {
  const isLead = context.leads.some((lead) => lead.id === args[0]);
  return isLead && args.length === 2 && args[1] === "--secondmate"
    ? ""
    : "only the start of a registered lead with --secondmate is permitted; a lead starts the workers";
}

function readRefusal(name, args, context) {
  for (const word of args) {
    if (name === "grep" && word.startsWith("-") && !GREP_OPTION.test(word)) {
      return `the option ${word} of grep is not permitted`;
    }
    const isPath = word.includes("/") || existsSync(path.resolve(context.cwd, word));
    if (isPath && !mayRead(context, word)) return `${word} is not a record or a message`;
  }
  return "";
}

function wordsOf(node) {
  const words = [];
  for (let index = 0; index < node.length; index += 1) {
    const token = node[index];
    if (token.type === "redir") {
      if (token.value === ">&" && token.inlineTarget) continue;
      if (![">", ">>"].includes(token.value) || node[index + 1]?.value !== "/dev/null") return null;
      index += 1;
      continue;
    }
    if (token.type !== "word" || !token.literal || token.unquotedExpansion) return null;
    words.push(token.value);
  }
  return words;
}

function scriptName(word, context) {
  const target = realPath(path.resolve(context.cwd, word));
  const isScript = word.includes("/") && path.dirname(target) === path.join(context.root, "bin");
  return isScript ? path.basename(target) : "";
}

function settingOf(word) {
  const name = word.slice(0, word.indexOf("="));
  return { name, value: word.slice(name.length + 1) };
}

function simpleCommandRefusal(words, context) {
  const start = words.findIndex((word) => !SETTING.test(word));
  if (start === -1) return "a command is absent";
  const settings = words.slice(0, start).map(settingOf);
  const wrong = settings.find(
    ({ name, value }) => name !== CORRELATION && (name !== "FM_HOME" || realPath(value) !== context.home),
  );
  if (wrong) return `the setting ${wrong.name} is not permitted`;
  const [command, ...args] = words.slice(start);
  if (TEXT_COMMANDS.has(command)) return "";
  if (READ_COMMANDS.has(command)) return readRefusal(command, args, context);
  const script = scriptName(command, context);
  if (/^fm-[a-z0-9-]+\.sh$/.test(script) && args.length === 1 && args[0] === "--help") return "";
  if (!Object.hasOwn(SCRIPTS, script)) return `the command ${command} is not one of its commands`;
  return SCRIPTS[script](args, { ...context, isRepeat: settings.some(({ name }) => name === CORRELATION) });
}

function commandRefusal(input, context) {
  if (input.run_in_background) return "a background start is not permitted";
  const lexed = new Lexer(input.command).tokenize();
  if (lexed.error) return "the command is not clear";
  const { nodes, separators } = splitProgram(lexed.tokens);
  if (nodes.length === 0) return "a command is absent";
  if (separators.some((separator) => !SEPARATORS.has(separator))) return "a background start is not permitted";
  for (const node of nodes) {
    const words = wordsOf(node);
    if (!words) return "a variable, a substitution, a wildcard, a group, and a redirection to a file are not permitted";
    const reason = simpleCommandRefusal(words, context);
    if (reason) return reason;
  }
  return "";
}

function refusal(payload, context) {
  const { tool_name: tool, tool_input: input = {} } = payload;
  if (ANSWER_TOOLS.has(tool)) return "";
  if (tool === "Bash") return commandRefusal(input, context);
  if (tool === "Skill") return SKILLS.has(input.skill) ? "" : `the skill ${input.skill} is not one of its skills`;
  if (tool === "Read") return mayRead(context, input.file_path) ? "" : `${input.file_path} is not a record or a message`;
  if (tool === "Write" || tool === "Edit") {
    return isRecord(context, input.file_path)
      ? ""
      : `${input.file_path} is not a record of the words of the user; use data/<name>/request.md, decision.md, or answer.md`;
  }
  return `the tool ${tool} is not one of its tools`;
}

function option(name) {
  const index = process.argv.indexOf(name);
  if (index === -1 || !process.argv[index + 1]) throw new Error(`${name} is necessary`);
  return realpathSync(process.argv[index + 1]);
}

const root = option("--root");
const home = option("--home");
const payload = JSON.parse(readFileSync(0, "utf8"));
const reason = refusal(payload, { root, home, cwd: payload.cwd ?? root, leads: readLeads(home) });
process.stdout.write(reason ? `deny\t${reason.replaceAll(/\s+/g, " ")}\n` : "allow\n");
