#!/usr/bin/env node
import { readFileSync } from "node:fs";
import { Lexer, splitProgram, commandPosition } from "./fm-arm-command-policy.mjs";

const MAX_DEPTH = 8;
const SHELLS = new Set(["sh", "bash", "zsh", "dash"]);
const KEYWORDS = new Set(["if", "then", "else", "elif", "while", "until", "do", "!", "time", "coproc"]);
const WRAPPERS = {
  nice: { valued: "n", operands: 0 },
  ionice: { valued: "cnpPu", operands: 0 },
  setsid: { valued: "", operands: 0 },
  stdbuf: { valued: "ioe", operands: 0 },
  flock: { valued: "wE", operands: 1 },
  watch: { valued: "nq", operands: 0 },
  sshpass: { valued: "pfdP", operands: 0 },
  unbuffer: { valued: "", operands: 0 },
  chronic: { valued: "", operands: 0 },
  strace: { valued: "abeEIoOpPsSuUX", operands: 0 },
  xargs: { valued: "adEILnPs", operands: 0 },
};
const FIND_ACTIONS = new Set(["-exec", "-execdir", "-ok", "-okdir"]);
const MENTIONS_PROGRAM = /(^|[^A-Za-z0-9_.-])(ssh|scp|sftp|rsync)($|[^A-Za-z0-9_.-])/;
const ROUTE_OPTIONS = new Set(["proxycommand", "localcommand", "knownhostscommand", "localforward", "remoteforward", "dynamicforward"]);
const SSH_URL = "ssh:" + "//";

const OPTIONS = {
  ssh: { flags: "46AaCfGgKkMNnqsTtVvXxYy", valued: "BbcDEeFIiJLlmOoPpQRSWw", route: "DLRWw" },
  scp: { flags: "346ABCOpqRrsTv", valued: "cDFiJloPSX", route: "DS" },
  sftp: { flags: "46AaCfNpqrv", valued: "BbcDFiJloPRSsX", route: "DS" },
};

const RSYNC_VALUED_SHORT = new Set(["f", "B", "T", "M"]);
const RSYNC_VALUED_LONG = new Set(["--exclude", "--include", "--filter", "--log-file", "--log-file-format", "--out-format", "--chmod", "--chown", "--port"]);

class Refusal extends Error {}

const unreadable = () => new Refusal("The check cannot read the host of this command.");
const unnamed = (host) => new Refusal(`The task does not name the host '${host}'.`);
const route = (what) => new Refusal(`'${what}' can reach a host that is not named.`);

const basename = (value) => value.split("/").filter(Boolean).at(-1) || value;
const isDynamic = (text) => text.includes("$") || text.includes("`");
const withoutScheme = (value) => (value.startsWith(SSH_URL) ? value.slice(SSH_URL.length) : value);

function requireHost(host, context) {
  if (!host || isDynamic(host)) throw unreadable();
  if (!context.hosts.has(host)) throw unnamed(host);
}

function hostOfUrl(rest) {
  const authority = rest.split("/")[0];
  const address = authority.slice(authority.lastIndexOf("@") + 1);
  const bracketed = address.match(/^\[([^\]]*)\]/);
  return bracketed ? bracketed[1] : address.split(":")[0];
}

function requireDestination(word, context) {
  if (word.subs.length > 0) throw unreadable();
  const host = word.value.startsWith(SSH_URL)
    ? hostOfUrl(withoutScheme(word.value))
    : word.value.slice(word.value.lastIndexOf("@") + 1);
  requireHost(host, context);
}

function requireJumpHosts(value, context) {
  if (value === "none") return;
  for (const hop of value.split(",")) requireHost(hostOfUrl(withoutScheme(hop)), context);
}

function examineSetting(word, context) {
  const match = word.value.match(/^\s*([^=\s]+)(?:\s*=\s*|\s+)?(.*)$/s);
  if (!match || isDynamic(match[1])) throw unreadable();
  const key = match[1].toLowerCase();
  const value = match[2];
  const carriesHost = key === "hostname" || key === "proxyjump" || key === "remotecommand" || ROUTE_OPTIONS.has(key);
  if (!carriesHost) return;
  if (word.subs.length > 0 || (key !== "remotecommand" && isDynamic(value))) throw unreadable();
  if (key === "hostname" && value !== "%h") requireHost(value, context);
  if (key === "proxyjump") requireJumpHosts(value, context);
  if (key === "remotecommand") examineProgram(value, context);
  if (ROUTE_OPTIONS.has(key) && value !== "none") throw route(`-o ${match[1]}`);
}

function examineOption(program, letter, argument, context) {
  if (OPTIONS[program].route.includes(letter)) throw route(`${program} -${letter}`);
  if (letter === "F" && argument.value !== "/dev/null") {
    throw new Refusal(`'${program} -F' reads a configuration file that can name another host.`);
  }
  if (letter === "J") {
    if (argument.subs.length > 0) throw unreadable();
    requireJumpHosts(argument.value, context);
  }
  if (letter === "o") examineSetting(argument, context);
}

function readCluster(program, words, index, context) {
  const value = words[index].value;
  for (let offset = 1; offset < value.length; offset += 1) {
    const letter = value[offset];
    if (OPTIONS[program].flags.includes(letter)) continue;
    if (!OPTIONS[program].valued.includes(letter)) throw unreadable();
    const attached = value.slice(offset + 1);
    const argument = attached ? { ...words[index], value: attached } : words[index + 1];
    if (argument) examineOption(program, letter, argument, context);
    return attached ? index + 1 : index + 2;
  }
  return index + 1;
}

const isOption = (word) => word !== undefined && word.value.length > 1 && word.value.startsWith("-");

function operandsOf(program, words, context, stopAfter) {
  const operands = [];
  let index = 0;
  let optionsEnded = false;
  while (index < words.length && operands.length < stopAfter) {
    if (!optionsEnded && words[index].value === "--") {
      optionsEnded = true;
      index += 1;
    } else if (!optionsEnded && isOption(words[index])) {
      index = readCluster(program, words, index, context);
    } else {
      operands.push(words[index]);
      index += 1;
    }
  }
  return { operands, rest: words.slice(index) };
}

function examineSsh(words, context, fed) {
  const { operands, rest } = operandsOf("ssh", words, context, 1);
  if (operands.length === 0) {
    if (fed) throw unreadable();
    return;
  }
  requireDestination(operands[0], context);
  let index = 0;
  while (isOption(rest[index]) && rest[index].value !== "--") index = readCluster("ssh", rest, index, context);
  const remote = rest.slice(rest[index]?.value === "--" ? index + 1 : index);
  if (remote.length > 0) examineProgram(remote.map((word) => word.value).join(" "), context);
}

function remoteHostOfCopy(word) {
  const value = word.value;
  const url = value.match(/^(?:scp|sftp|rsync):[/][/](.*)$/);
  if (url) return { host: hostOfUrl(url[1]) };
  const bracketed = value.match(/^(?:[^/:[]*@)?\[([^\]]*)\]:/);
  if (bracketed) return { host: bracketed[1] };
  const colon = value.indexOf(":");
  const slash = value.indexOf("/");
  if (colon > 0 && (slash === -1 || colon < slash)) {
    return { host: value.slice(value.lastIndexOf("@", colon) + 1, colon) };
  }
  const isPath = /^([/]|[.][/]|[.][.][/]|~[/])/.test(value);
  if (!isPath && (word.subs.length > 0 || isDynamic(value))) throw unreadable();
  return null;
}

function examineCopy(word, context) {
  const remote = remoteHostOfCopy(word);
  if (!remote) return;
  if (word.subs.length > 0 && !/^[^$`]*:/.test(word.value)) throw unreadable();
  requireHost(remote.host, context);
}

function examineScp(words, context, fed) {
  const { operands } = operandsOf("scp", words, context, Infinity);
  if (fed && operands.length === 0) throw unreadable();
  for (const operand of operands) examineCopy(operand, context);
}

function examineSftp(words, context, fed) {
  const { operands } = operandsOf("sftp", words, context, 1);
  if (operands.length === 0) {
    if (fed) throw unreadable();
    return;
  }
  const [word] = operands;
  if (word.subs.length > 0) throw unreadable();
  const remote = remoteHostOfCopy(word);
  requireHost(remote ? remote.host : word.value.slice(word.value.lastIndexOf("@") + 1).split("/")[0], context);
}

function examineTransport(word, context) {
  if (word.subs.length > 0) throw unreadable();
  const lexed = new Lexer(word.value).tokenize();
  if (lexed.error) throw unreadable();
  const [program, ...rest] = lexed.tokens.filter((token) => token.type === "word");
  if (!program || basename(program.value) !== "ssh") throw route(word.value);
  const { operands } = operandsOf("ssh", rest, context, Infinity);
  for (const operand of operands) requireDestination(operand, context);
}

function rsyncShortArgument(words, index) {
  const value = words[index].value;
  const at = [...value].findIndex((letter, offset) => offset > 0 && (letter === "e" || RSYNC_VALUED_SHORT.has(letter)));
  if (at === -1) return { next: index, shell: null };
  const attached = value.slice(at + 1);
  const argument = attached ? { ...words[index], value: attached } : words[index + 1];
  return { next: attached ? index : index + 1, shell: value[at] === "e" ? argument : null };
}

function readRsyncOption(words, index, context) {
  const value = words[index].value;
  const attached = (prefix) => ({ ...words[index], value: value.slice(prefix.length) });
  if (value.startsWith("--rsh=")) examineTransport(attached("--rsh="), context);
  if (value.startsWith("--rsync-path=")) examineProgram(attached("--rsync-path=").value, context);
  if (value === "--rsh" && words[index + 1]) {
    examineTransport(words[index + 1], context);
    return index + 1;
  }
  if (RSYNC_VALUED_LONG.has(value)) return index + 1;
  if (value.startsWith("--")) return index;
  const { next, shell } = rsyncShortArgument(words, index);
  if (shell) examineTransport(shell, context);
  return next;
}

function examineRsync(words, context, fed) {
  const operands = [];
  for (let index = 0; index < words.length; index += 1) {
    if (words[index].value === "--") {
      operands.push(...words.slice(index + 1));
      break;
    }
    if (isOption(words[index])) index = readRsyncOption(words, index, context);
    else operands.push(words[index]);
  }
  if (fed && operands.length === 0) throw unreadable();
  for (const operand of operands) examineCopy(operand, context);
}

const PROGRAMS = { ssh: examineSsh, scp: examineScp, sftp: examineSftp, rsync: examineRsync };

function invocations(position) {
  const { words, index, command } = position;
  if (!command) return [];
  const name = basename(command.value);
  if (Object.hasOwn(PROGRAMS, name)) return [{ name, args: words.slice(index + 1) }];
  return [];
}

function wrappedCommand(name, tail) {
  const { valued, operands } = WRAPPERS[name];
  let index = 0;
  while (isOption(tail[index])) {
    const value = tail[index].value;
    index += 1;
    if (value === "--") break;
    const at = value.startsWith("--") ? -1 : [...value].findIndex((letter, offset) => offset > 0 && valued.includes(letter));
    if (at !== -1 && at === value.length - 1) index += 1;
  }
  return tail.slice(index + operands);
}

function wrappedCommands(position) {
  const { words, index, command } = position;
  if (!command) return [];
  const name = basename(command.value);
  const tail = words.slice(index + 1);
  if (name === "find") {
    return tail.flatMap((word, at) => (FIND_ACTIONS.has(word.value) ? [{ words: tail.slice(at + 1), fed: false }] : []));
  }
  if (!Object.hasOwn(WRAPPERS, name)) return [];
  return [{ words: wrappedCommand(name, tail), fed: name === "xargs" }];
}

function nestedPrograms(position, tokens) {
  const { words, index, command } = position;
  if (!command) return [];
  const name = basename(command.value);
  const tail = words.slice(index + 1);
  const bodies = tokens
    .filter((token) => token.type === "redir" && typeof token.heredoc === "string")
    .map((token) => token.heredoc)
    .concat(tokens.flatMap((token, at) => (token.type === "redir" && token.value === "<<<" && tokens[at + 1] ? [tokens[at + 1].value] : [])));
  if (name === "eval") return [tail.map((word) => word.value).join(" ")];
  if (name === "trap") return tail.slice(0, 1).map((word) => word.value);
  if (name === "watch") return [wrappedCommand(name, tail).map((word) => word.value).join(" ")];
  if (name === "flock" && wrappedCommand(name, tail)[0]?.value === "-c") return [wrappedCommand(name, tail)[1]?.value ?? ""];
  if (name === "ssh") return bodies;
  if (!SHELLS.has(name)) return [];
  const flag = tail.findIndex((word) => /^-[A-Za-z]*c[A-Za-z]*$/.test(word.value));
  if (flag === -1) return bodies;
  const payload = tail.slice(flag + 1).find((word) => word.value !== "--");
  return payload ? [payload.value] : [];
}

function withoutKeywords(tokens) {
  let start = 0;
  while (tokens[start]?.type === "word" && !tokens[start].quoted && KEYWORDS.has(tokens[start].value)) start += 1;
  return tokens.slice(start);
}

function examineNode(tokens, context) {
  for (const [at, token] of tokens.entries()) {
    const isArray = tokens[at - 1]?.type === "word" && /^[A-Za-z_][A-Za-z0-9_]*\+?=$/.test(tokens[at - 1].value);
    if (token.type === "group" && !isArray) examineProgram(token.content, context);
    for (const substitution of token.subs || []) examineProgram(substitution.content, context);
    const transport = token.type === "word" && token.value.match(/^RSYNC_RSH=(.*)$/s);
    if (transport) examineTransport({ ...token, value: transport[1] }, context);
  }
  examineCommand(withoutKeywords(tokens), context, false);
}

function examineCommand(command, context, isFed) {
  if (context.depth >= MAX_DEPTH) throw unreadable();
  const position = commandPosition(command);
  for (const payload of position.wrapperPayloads) examineProgram(payload, context);
  if (position.unresolvedWrapperOption && position.words.some((word) => MENTIONS_PROGRAM.test(word.value))) {
    throw unreadable();
  }
  for (const { name, args } of invocations(position)) PROGRAMS[name](args, context, isFed);
  for (const { words, fed } of wrappedCommands(position)) examineCommand(words, { ...context, depth: context.depth + 1 }, isFed || fed);
  for (const nested of nestedPrograms(position, command)) examineProgram(nested, context);
}

function examineProgram(source, context) {
  if (context.depth >= MAX_DEPTH) throw unreadable();
  const lexed = new Lexer(source.replace(/\\\r?\n/g, "")).tokenize();
  if (lexed.error) {
    if (MENTIONS_PROGRAM.test(source)) throw unreadable();
    return;
  }
  const deeper = { ...context, depth: context.depth + 1 };
  for (const node of splitProgram(lexed.tokens).nodes) examineNode(node, deeper);
}

export function decide(command, hosts) {
  try {
    examineProgram(command, { hosts: new Set(hosts), depth: 0 });
    return "";
  } catch (error) {
    if (error instanceof Refusal) return error.message;
    throw error;
  }
}

function commandOfInput(text) {
  const command = JSON.parse(text).tool_input?.command ?? "";
  if (typeof command !== "string") throw new TypeError("tool_input.command is not a text");
  return command;
}

function main(hosts) {
  const named = hosts.length > 0 ? hosts.join(", ") : "none";
  let reason;
  try {
    reason = decide(commandOfInput(readFileSync(0, "utf8")), hosts);
  } catch {
    reason = "The check cannot read this command.";
  }
  if (!reason) return;
  process.stderr.write(`named-host: refused. ${reason} Named: ${named}.\n`);
  process.exitCode = 2;
}

main(process.argv.slice(2));
