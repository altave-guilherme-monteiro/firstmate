def contract_fields:
  ["schema", "version", "worker", "type", "task", "success", "delivery", "item", "priority",
   "references", "memory", "machine", "model", "effort", "skills", "tools", "hooks", "helper",
   "limits", "quality", "budget", "record", "examines"];

def body_fields: {
  "question": ["key", "question", "options", "recommendation", "waits"],
  "blocked": ["key", "needs", "tried"],
  "wait": ["key", "on", "until", "clears"],
  "result": ["delivery", "head", "success", "skills_used", "open", "record"],
  "proof": ["of", "head", "verdict", "success"],
  "answer": ["key", "choice"],
  "change": ["reason", "changed"],
  "fix-list": ["failures"],
  "stop": ["reason"]
};

def shown: tojson | .[1:-1];
def one_of($values): . as $value | any($values[]; . == $value);
def matches($pattern): type == "string" and test($pattern);
def text: matches("\\S");
def texts: type == "array" and all(.[]; text);
def one_line: text and (test("[[:cntrl:]\\x{061C}\\x{200E}\\x{200F}\\x{2028}-\\x{202E}\\x{2066}-\\x{2069}]") | not);
def integer_from($least): type == "number" and . == floor and . >= $least;
def record_values:
  type == "object" and all(.[]; if type == "string" then text else type | one_of(["number", "boolean"]) end);
def task_name: matches("^[A-Za-z0-9][A-Za-z0-9._-]*\\z");
def criterion_name: matches("^[A-Za-z][A-Za-z0-9_-]*\\z");
def type_name: matches("^[a-z][a-z-]*@v[1-9][0-9]*\\z");
def key_name: matches("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\\z");
def script_key: matches("^(contract-check|early-stop)\\z|^(pending-reply|captain-hold|remote-reply-continuity)-");
def commit: matches("^[0-9a-f]{40}\\z");
def real_time:
  sub("T(?<time>[0-9]{2}:[0-9]{2})Z"; "T\(.time):00Z")
  | . as $time
  | try (fromdateiso8601 | todateiso8601 == $time) catch false;
def utc_time: matches("^[0-9]{4}(-[0-9]{2}){2}T[0-9]{2}(:[0-9]{2}){1,2}Z\\z") and real_time;
def run_name: key_name;
def reviewer_type: matches("^reviewer@");
def proof_outcomes: ["pass", "fail", "not-run"];
def from_lead: one_of(["answer", "change", "fix-list", "stop"]);

def need($at; $name; check; $reason):
  if has($name) | not then "\($at).\($name): is necessary"
  elif .[$name] | check then empty
  else "\($at).\($name): \($reason)"
  end;

def may($at; $name; check; $reason):
  select(has($name)) | need($at; $name; check; $reason);

def only($at; $names):
  (keys_unsorted - $names)[] | "\($at).\(tojson): is not a field";

def members($at; $names; check; $reason):
  objects | only($at; $names), need($at; $names[]; check; $reason);

def check_text_of_criterion:
  "contract.success.\(.key | shown)" as $at
  | if .key | criterion_name | not then "\($at): is not a criterion name"
    elif .value | text then empty
    else "\($at): must be a text"
    end;

def examines_problems:
  (select(has("examines") and (.type | reviewer_type | not)) | "contract.examines: only a reviewer examines a task"),
  may("contract"; "examines"; type == "object"; "must be an object"),
  (.worker as $reviewer
    | .examines | objects
    | only("contract.examines"; ["task", "head", "work"]),
      need("contract.examines"; "task"; task_name; "is not a task identifier"),
      need("contract.examines"; "head"; . == null or commit; "must be a full commit or null"),
      need("contract.examines"; "work"; one_of(["back-end", "front-end", "devops", "design", "requirements"]);
        "must be back-end, front-end, devops, design, or requirements"),
      (select(has("task") and .task == $reviewer) | "contract.examines.task: must not be the task of the reviewer"));

def contract_problems:
  if type != "object" then "contract: must be an object"
  else
    only("contract"; contract_fields),
    need("contract"; "schema"; . == "fm-contract.v1"; "must be fm-contract.v1"),
    need("contract"; "version"; integer_from(1); "must be an integer from 1"),
    need("contract"; "worker"; task_name; "is not a task identifier"),
    need("contract"; "type"; type_name; "must have the form <type>@v<number>"),
    need("contract"; "task"; type == "object"; "must be an object"),
    (.task | members("contract.task"; ["goal", "source", "not_this"]; text; "must be a text")),
    need("contract"; "success"; type == "object" and length > 0; "needs one or more criteria"),
    (.success | objects | to_entries[] | check_text_of_criterion),
    need("contract"; "delivery"; one_of(["pr", "branch", "document", "page"]); "must be pr, branch, document, or page"),
    may("contract"; "item", "machine", "model", "effort", "helper"; text; "must be a text"),
    may("contract"; "priority"; one_of(["high", "normal", "low"]); "must be high, normal, or low"),
    may("contract"; "references", "tools", "hooks"; texts; "must be a list of texts"),
    may("contract"; "skills"; texts and length <= 3; "must be a list of three texts at most"),
    may("contract"; "memory"; type == "object" and all(.[]; one_of(["used", "not related"])); "each value must be used or not related"),
    may("contract"; "limits", "quality", "budget"; type == "object"; "must be an object"),
    (.limits | members("contract.limits"; ["write", "hidden", "forbidden"]; texts; "must be a list of texts")),
    (.quality | members("contract.quality"; ["commit", "pr", "proof"]; text; "must be a text")),
    (.budget | members("contract.budget"; ["minutes", "tokens"]; integer_from(1); "must be a positive integer")),
    may("contract"; "record"; record_values; "each value must be a text, a number, or a boolean"),
    examines_problems
  end;

def key_problems:
  need("message"; "key"; key_name; "must have 64 characters at most from letters, digits, dot, hyphen, and underscore"),
  (.key | select(script_key) | "message.key: is a key of a script");

def evaluation_problems($names; $states; $states_reason; proof_form; $proof_reason):
  need("message"; "success"; type == "object"; "must be an object"),
  (.success | objects
    | (($names - keys)[] | "message.success.\(shown): is absent"),
      ((keys - $names)[] | "message.success.\(shown): is not a criterion of the contract"),
      (to_entries[]
        | "message.success.\(.key | shown)" as $at
        | .value
        | if type != "object" then "\($at): must be an object"
          else
            (.state == "not-run" and ("not-run" | one_of($states))) as $skipped
            | only($at; ["state"] + (if $skipped then ["why"] elif .state == "fail" then ["proof", "why"] else ["proof"] end)),
              need($at; "state"; one_of($states); $states_reason),
              (select($skipped | not) | need($at; "proof"; proof_form; $proof_reason)),
              (select($skipped or .state == "fail") | need($at; "why"; text; "must be a text"))
          end));

def result_evaluation_problems($names):
  evaluation_problems($names; ["pass", "fail"]; "must be pass or fail"; text; "must be a text");

def proof_evaluation_problems($contract):
  ($contract | has("examines")) as $examined
  | evaluation_problems($contract.success | keys; proof_outcomes; "must be pass, fail, or not-run";
      if $examined then run_name else text end;
      if $examined then "must be the name of a run" else "must be a text" end);

def examined_problems($examines):
  select($examines != null)
  | may("message"; "of"; . == $examines.task; "must be the examined task of the contract"),
    may("message"; "head"; . == $examines.head; "must be the examined commit of the contract");

def expected_verdict:
  if any(.[]; .state? == "fail") then "fail"
  elif all(.[]; .state? == "pass") then "pass"
  else "not-run"
  end;

def verdict_problems:
  need("message"; "verdict"; one_of(proof_outcomes); "must be pass, fail, or not-run"),
  (select((.verdict | one_of(proof_outcomes)) and (.success | type == "object"))
    | select(.verdict != (.success | expected_verdict))
    | "message.verdict: does not agree with the criteria");

def result_head_problems($contract):
  if $contract.delivery | one_of(["document", "page"])
  then need("message"; "head"; . == null; "must be null for an investigation")
  else need("message"; "head"; commit; "must be a full commit")
  end;

def sender_problems($kind; $contract):
  ($contract.type | reviewer_type) as $reviewer
  | if $kind == "proof" and ($reviewer | not) then "message.type: only a reviewer sends a proof"
    elif $kind == "result" and $reviewer then "message.type: a reviewer sends a proof, not a result"
    else empty
    end;

def failure_problems($names):
  need("message"; "failures"; type == "array" and length > 0; "needs one or more failures"),
  (.failures | arrays | to_entries[]
    | "message.failures[\(.key)]" as $at
    | .value
    | if type != "object" then "\($at): must be an object"
      else
        only($at; ["criterion", "see"]),
        need($at; "criterion"; one_of($names); "is not a criterion of the contract"),
        need($at; "see"; text; "must be a text")
      end);

def body_problems($kind; $contract):
  if $kind == "question" then
    key_problems,
    need("message"; "question", "waits"; text; "must be a text"),
    need("message"; "options"; texts and length >= 2; "needs two or more texts"),
    need("message"; "recommendation"; text; "must be a text"),
    ((.options | arrays) as $options
      | may("message"; "recommendation"; one_of($options); "is not one of the options"))
  elif $kind == "blocked" then
    key_problems,
    need("message"; "needs"; text; "must be a text"),
    need("message"; "tried"; texts and length > 0; "needs one or more texts")
  elif $kind == "wait" then
    key_problems,
    need("message"; "on"; one_of(["session-job", "external"]); "must be session-job or external"),
    need("message"; "until"; utc_time; "must be a UTC time such as 2026-12-23T05:00Z"),
    need("message"; "clears"; text; "must be a text")
  elif $kind == "result" then
    need("message"; "delivery"; text; "must be a text"),
    result_head_problems($contract),
    result_evaluation_problems($contract.success | keys),
    need("message"; "skills_used", "open"; texts; "must be a list of texts"),
    may("message"; "record"; record_values; "each value must be a text, a number, or a boolean")
  elif $kind == "proof" then
    need("message"; "of"; task_name; "is not a task identifier"),
    need("message"; "head"; . == null or commit; "must be a full commit or null"),
    examined_problems($contract.examines),
    verdict_problems,
    proof_evaluation_problems($contract)
  elif $kind == "answer" then
    key_problems,
    need("message"; "choice"; text; "must be a text")
  elif $kind == "change" then
    need("message"; "reason"; text; "must be a text"),
    need("message"; "changed"; type == "array" and length > 0 and all(.[]; one_of(contract_fields)); "needs one or more field names of the contract")
  elif $kind == "fix-list" then
    failure_problems($contract.success | keys)
  else
    need("message"; "reason"; text; "must be a text")
  end;

def message_problems($contract):
  if type != "object" then "message: must be an object"
  elif .type | one_of(body_fields | keys) | not then "message.type: is not a message name"
  elif $contract == null and .type != "blocked" then "message.type: only blocked is permitted without a readable contract"
  else
    .type as $type
    | only("message"; ["schema", "type", "worker", "contract"]
        + (if $type | from_lead then [] else ["summary", "at", "seen"] end)
        + body_fields[$type]),
      need("message"; "schema"; . == "fm-message.v1"; "must be fm-message.v1"),
      need("message"; "worker";
        if $contract then . == $contract.worker else task_name end;
        if $contract then "must be the worker of the contract" else "is not a task identifier" end),
      need("message"; "contract";
        if $contract then . == $contract.version else integer_from(1) end;
        if $contract then "must be the version of the contract" else "must be an integer from 1" end),
      (select($type | from_lead | not)
        | need("message"; "summary"; one_line and length <= 200; "must be one line of 200 characters at most, without control or direction characters"),
          need("message"; "at"; integer_from(0); "must be a Unix time in seconds"),
          need("message"; "seen"; integer_from(0); "must be an integer from 0")),
      (select($contract) | sender_problems($type; $contract)),
      body_problems($type; $contract)
  end;

def single: if length == 1 then .[0] else "" end;

($ARGS.named.contract // [] | single) as $contract
| $ARGS.named.message as $messages
| [if $messages == null or $contract != null then $contract | contract_problems else empty end] as $unreadable
| if $unreadable != [] then $unreadable
  elif $messages == null then []
  else [$messages | single | message_problems($contract)]
  end
| if . == [] then empty
  else map(. + "\n") | add | halt_error(1)
  end
