#!/usr/bin/env node
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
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
const READ_OPTIONS = {
  cat: /^-[AbeEnstTv]+$/,
  grep: /^-(?:[EFHchilnoqvwx]+|[ABCm]?[0-9]+)$/,
  head: /^-(?:[cn]?[0-9]+|[cnqv])$/,
  ls: /^-[1aAdFhlrSt]+$/,
  tail: /^-(?:[cn]?[0-9]+|[cnqv])$/,
  wc: /^-[clmwL]+$/,
};
const SCRIPTS_WITH_HELP = new Set([
  "fm-afk-contract.sh",
  "fm-afk-launch.sh",
  "fm-afk-return.sh",
  "fm-afk-start.sh",
  "fm-bearings-snapshot.sh",
  "fm-branch-report.sh",
  "fm-captain-hold.sh",
  "fm-control.sh",
  "fm-fleet-snapshot.sh",
  "fm-fleet-view.sh",
  "fm-send.sh",
  "fm-session-start.sh",
  "fm-startup-network.sh",
  "fm-supervision-instructions.sh",
  "fm-tasks-axi.sh",
]);
const SEPARATORS = new Set([";", "&&", "||", "|", "newline"]);
const UNCLEAR_TEXT = /[^\P{Cc}\n\t]|\$['"]/u;
const UNCLEAR_REDIRECTION = /[<>]&(?![12](?:[\s;|)]|$))/;
const RECORD_FILE =
  /^data\/(?:handoff\.md|[A-Za-z0-9][A-Za-z0-9._-]*\/(?:request\.md|decision\.md|answer\.md|spec\.json))$/;
const ITEM_KEY = /(?:^|[^A-Za-z0-9_/-])(?:work|personal)\/items\/[A-Za-z0-9_][A-Za-z0-9_-]*/;
const SCRUM_MASTER = /(?:^|-)scrum-master$/;
const SECRET_NAME = /^\.env|token|credential|secret/i;
const SETTING = /^[A-Za-z_][A-Za-z0-9_]*=/;
const FIELD_NAME = /^[a-z_]+$/;
const FILE_OPTION = /^--(?:decision-file|evidence-file|note-file|path|spec|words-file)(?:=|$)/;
const CORRELATION = "FM_PENDING_REPLY_EXISTING_CORR";

const SCRIPTS = {
  "fm-afk-contract.sh": forms("field", "live-workers", "mode", "readback", "validate", "words"),
  "fm-afk-launch.sh": forms("enter", "quiet-check", "reconcile", "start", "start-native", "stop"),
  "fm-afk-return.sh": forms(undefined, "begin", "catchup-summary", "check", "guard"),
  "fm-afk-start.sh": forms(undefined),
  "fm-bearings-snapshot.sh": stateOnly,
  "fm-branch-outcome.sh": forms("lookup", "mark-processed", "notices", "present", "unprocessed", "unread"),
  "fm-branch-report.sh": stateOnly,
  "fm-captain-hold.sh": forms(
    "adopt",
    "answer",
    "answers",
    "bind",
    "binding",
    "complete",
    "decide",
    "diverged",
    "due",
    "hold",
    "list",
    "open",
    "reconcile",
    "released",
    "unbind",
    "verify",
    "veto",
  ),
  "fm-contributions.sh": forms("ack", "pending"),
  "fm-control.sh": leadControl,
  "fm-crew-state.sh": stateOnly,
  "fm-fleet-snapshot.sh": stateOnly,
  "fm-fleet-view.sh": stateOnly,
  "fm-inbox.sh": forms("announce", "drain", "list", "note", "ready", "receipts", "reply", "status"),
  "fm-operational-input.sh": openMessage,
  "fm-peek.sh": stateOnly,
  "fm-send.sh": message,
  "fm-session-start.sh": forms(undefined),
  "fm-spawn.sh": leadStart,
  "fm-startup-network.sh": forms("report"),
  "fm-supervision-instructions.sh": stateOnly,
  "fm-tasks-axi.sh": forms("list", "show"),
  "fm-uptime.sh": forms("show"),
  "fm-wake-drain.sh": stateOnly,
  "fm-watch-arm.sh": stateOnly,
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

function targetOf(context, value) {
  const isClear = typeof value === "string" && !value.startsWith("~") && !value.split("/").includes("..");
  return isClear ? realPath(path.resolve(context.cwd, value)) : "";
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

function isLongOutput(context, target) {
  const settings = process.env.CLAUDE_CONFIG_DIR || path.join(homedir(), ".claude");
  const project = path.join(settings, "projects", context.root.replaceAll(/[^A-Za-z0-9]/g, "-"));
  return existsSync(project) && isInside(realPath(project), target) && target.split(path.sep).includes("tool-results");
}

function mayRead(context, value) {
  const target = targetOf(context, value);
  if (!target || SECRET_NAME.test(path.basename(target))) return false;
  if (target === path.join(context.root, "AGENTS.md") || isLongOutput(context, target)) return true;
  const own = [path.join(context.home, "data"), path.join(context.home, "state"), path.join(context.root, "docs")];
  const others = context.leads
    .filter((lead) => lead.home)
    .flatMap((lead) => [path.join(lead.home, "data"), path.join(lead.home, "state")]);
  return [...own, ...others].some((folder) => existsSync(folder) && isInside(realPath(folder), target));
}

function isRecord(context, value) {
  const target = targetOf(context, value);
  return isInside(context.home, target) && RECORD_FILE.test(path.relative(context.home, target));
}

function notARecord(value) {
  return `${value} is not a record or a message`;
}

function forms(...names) {
  return (args, context) => {
    const [form, ...rest] = args;
    if (!names.includes(form)) {
      return `only these forms are permitted: ${names.map((name) => name ?? "no argument").join(", ")}`;
    }
    if (form === "field" && !FIELD_NAME.test(rest[0] ?? "")) return "the name of the field is not clear";
    const files = rest.filter((_, index) => FILE_OPTION.test(rest[index - 1] ?? "") || rest[index].match(FILE_OPTION)?.[0].endsWith("="));
    const wrong = [...files, ...(form === "adopt" ? rest.slice(0, 1) : [])].find((file) => !mayRead(context, file));
    return wrong === undefined ? "" : notARecord(wrong);
  };
}

function stateOnly(args, context) {
  const wrong = args.find((word) => word.includes("/") && !mayRead(context, word));
  return wrong === undefined ? "" : notARecord(wrong);
}

function openMessage(args, context) {
  const [form, file, ...rest] = args;
  return form === "open" && rest.length === 0 && mayRead(context, file)
    ? ""
    : "only open with the path of a message is permitted";
}

function message(args, context) {
  const [target, option, key, ...text] = args;
  if (!context.leads.some((lead) => lead.id === target)) return `${target ?? "nothing"} is not a registered agent`;
  if (args.includes("--key")) return "a key is not a message";
  const isAnswer = option === "--resolve-key" && key !== undefined && text.length > 0;
  if (SCRUM_MASTER.test(target) || isAnswer || context.isRepeat) return "";
  return ITEM_KEY.test(args.slice(1).join(" "))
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

function readRefusal(command, args, context) {
  const option = args.find((word) => word.startsWith("-") && !READ_OPTIONS[command].test(word));
  if (option) return `the option ${option} of ${command} is not permitted`;
  const words = args.filter((word) => !word.startsWith("-"));
  if (command === "ls" && words.length === 0) return "ls needs the path of a record";
  const paths = words.filter((word) => /^~|\u002f/.test(word) || existsSync(path.resolve(context.cwd, word)));
  const wrong = paths.find((word) => !mayRead(context, word));
  return wrong === undefined ? "" : notARecord(wrong);
}

function dateRefusal(args) {
  return args.length === 0 || (args.length === 1 && args[0].startsWith("+")) ? "" : "date takes only a +format";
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
  const target = word.includes("/") ? targetOf(context, word) : "";
  return path.dirname(target) === path.join(context.root, "bin") ? path.basename(target) : "";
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
  if (command === "echo" || command === "true") return "";
  if (command === "date") return dateRefusal(args);
  if (Object.hasOwn(READ_OPTIONS, command)) return readRefusal(command, args, context);
  const script = scriptName(command, context);
  if (!Object.hasOwn(SCRIPTS, script)) return `the command ${command} is not one of its commands`;
  if (args.length === 1 && args[0] === "--help" && SCRIPTS_WITH_HELP.has(script)) return "";
  if (args[0] === "--help") return `${script} has no help that is safe to start`;
  return SCRIPTS[script](args, { ...context, isRepeat: settings.some(({ name }) => name === CORRELATION) });
}

function commandRefusal(input, context) {
  if (input.run_in_background) return "a background start is not permitted";
  if (UNCLEAR_TEXT.test(input.command)) return "a control character and the quotes $' and $\" are not permitted";
  if (UNCLEAR_REDIRECTION.test(input.command)) return "only the redirections 2>&1 and >&2 are permitted";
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
  if (tool === "Read") return mayRead(context, input.file_path) ? "" : notARecord(input.file_path);
  if (tool === "Write" || tool === "Edit") {
    return isRecord(context, input.file_path)
      ? ""
      : `${input.file_path} is not a record of the words of the user; use data/<name>/request.md, decision.md, answer.md, or spec.json`;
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
