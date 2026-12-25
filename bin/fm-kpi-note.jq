def one_of($values): . as $value | any($values[]; . == $value);
def matches($pattern): type == "string" and test($pattern);
def name: matches("^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}\\z");
def worker_type: matches("^[a-z][a-z-]*@v[1-9][0-9]*\\z");
def account_label: matches("^[A-Za-z0-9-]+\\z");
def amount: type == "number" and . >= 0;
def tally: reduce .[] as $key ({}; .[$key] += 1);

def signal_lines:
  [inputs | split("\t") | select(length == 4 and (.[0] | matches("^[0-9]+\\z")) and (.[2] | name))
    | {time: (.[0] | tonumber), kind: .[1], name: .[2], value: .[3]}];

def seconds_of_each_value($start; $end):
  sort_by(.time) as $lines
  | reduce range($lines | length) as $i ({up: 0, absent: 0, unreachable: 0, planned: 0};
      $lines[$i] as $line
      | ([$line.time + 120, ($lines[$i + 1].time // $end), $end] | min) as $stop
      | ([$line.time, $start] | max) as $first
      | if has($line.value) and $stop > $first then .[$line.value] += $stop - $first else . end);

def agent_values($start; $end; $expected):
  (map(select(.kind == "agent")) | group_by(.name)
    | map({key: .[0].name, value: seconds_of_each_value($start; $end)}) | from_entries) as $measured
  | ($expected | map({key: ., value: ([] | seconds_of_each_value($start; $end))}) | from_entries) + $measured
  | if . == {} then null else . end;

def machine_values($start; $end):
  map(select(.kind == "machine" and .time >= $start and .time < $end)
    | .name as $name
    | [.value | scan("([a-z0-9_]+)=([0-9]+(?:\\.[0-9]+)?)(?: |$)") | {key: .[0], value: (.[1] | tonumber)}] | from_entries
    | select((.mem_avail_mb | amount) and (.load1 | amount) and (.cores | amount) and (.disk_free_mb | amount))
    | {name: $name, memory: .mem_avail_mb, load: .load1, cores, disk: .disk_free_mb});

def machines_joined:
  group_by(.name) | map({name: .[0].name, memory: (map(.memory) | min), disk: (map(.disk) | min)} + (max_by(.load) | {load, cores}));

def signal_values($start; $end; $expected):
  signal_lines
  | {agents: agent_values($start; $end; $expected),
     machines: (machine_values($start; $end) | if . == [] then null else machines_joined end)};

def events($end):
  [inputs | try fromjson catch empty | objects
    | select((.ts | amount) and .ts < $end and (.task | type == "string"))];

def open_run($event):
  $event.task as $task
  | if .open[$task] == null then .open[$task] = (.runs | length) | .runs += [{task: $task, start: null, lead: false}] else . end;

def runs($leads):
  reduce .[] as $event ({open: {}, runs: []};
    $event.task as $task
    | if $event.event == "task.dispatched" then
        .open[$task] = (.runs | length)
        | .runs += [{task: $task, start: $event.ts, lead: ($event.kind == "secondmate")}]
      elif $event.event == "task.finished" then
        open_run($event) | .open[$task] as $run
        | if .runs[$run].finished then .
          else ($event.of | if type == "string" then . else null end) as $of
          | .runs[$run] += {finished: $event, of: $of, of_run: (if $of then .open[$of] else null end)}
          end
      elif $event.event == "task.status" and ($event.state | one_of(["done", "failed"])) then
        open_run($event) | .open[$task] as $run
        | if .runs[$run].answered then . else .runs[$run] += {answered: $event.ts, answer: $event.text} end
      else . end)
  | .runs | map(select((.lead or (.task | one_of($leads))) | not));

def time_to_result(in_day):
  map(select(.answered != null and (.answered | in_day)))
  | {seconds: map(select(.start != null) | .answered - .start), missing: (map(select(.start == null)) | length)};

def time_to_merge(in_day):
  (reduce (.[] | select(.event == "task.pr_ready" and (.pr | type == "string"))) as $event ({};
    .[$event.pr] //= $event.ts)) as $ready
  | map(select(.event == "task.merged" and (.pr | type == "string"))) | group_by(.pr) | map(min_by(.ts))
  | map(select(.ts | in_day) | if $ready[.pr] then .ts - $ready[.pr] else null end)
  | {seconds: map(values), missing: (map(select(. == null)) | length)};

def reviews: map(select(.finished.type | matches("^reviewer@v")));

def first_verdict:
  if .answer | matches("^ *proof (pass|fail|not-run): ") then .answer | capture("^ *proof (?<verdict>[a-z-]+): ").verdict else null end;

def first_proofs(in_day):
  (reviews | map(select(.of == null and (.finished.ts | in_day))) | length) as $without_task
  | reviews | map(select(.of != null)) | group_by([.of, .of_run]) | map(min_by(.finished.ts))
  | map(select(.finished.ts | in_day) | first_verdict)
  | {accepted: (map(select(. == "pass")) | length), total: (map(values) | length),
     missing: ((map(select(. == null)) | length) + $without_task)};

def reviewed_items(in_day):
  reviews | map(select(.finished.item | type == "string")) | group_by(.finished.item)
  | map(select(map(.finished.ts) | max | in_day));

def reviews_of_items(in_day):
  {counts: (reviewed_items(in_day) | map(length)),
   missing: (reviews | map(select((.finished.item | type != "string") and (.finished.ts | in_day))) | length)};

def complete_tokens:
  type == "object" and ([.input, .output, .cache_read, .cache_write] | all(amount));

def tokens_of_items(in_day):
  . as $runs
  | reviewed_items(in_day)
  | map(select(group_by([.of, .of_run]) | all(max_by(.finished.ts).finished.result == "pass")) | .[0].finished.item)
  | map(. as $item | $runs | map(select(.finished.item == $item) | .finished.tokens))
  | {items: map(select(all(complete_tokens))
       | {input: (map(.input) | add), output: (map(.output) | add),
          cache_read: (map(.cache_read) | add), cache_write: (map(.cache_write) | add)}),
     missing: (map(.[] | select(complete_tokens | not)) | length)};

def accounts(in_day):
  map(.finished | select(. != null and (.ts | in_day)))
  | (map(select(.tenant | type != "string")) | length) as $without_tenant
  | map(select(.tenant == "work") | .account | if account_label then . else null end)
  | {labels: (map(values) | tally), missing: ((map(select(. == null)) | length) + $without_tenant), total: length};

def record_values($start; $end; $leads):
  def in_day: . >= $start and . < $end;
  events($end)
  | if . == [] then null
    else . as $events | runs($leads)
    | {record_started: ($events | map(.ts) | min > $start),
       early_stops: ($events | map(select(.event == "task.status" and .key == "early-stop" and .state == "blocked" and (.ts | in_day))
         | [.task, .text]) | unique | length),
       refused_starts: ($events | map(select(.event == "task.start_refused").ts)
         | if . == [] then null else map(select(in_day)) | length end),
       order_to_result: time_to_result(in_day),
       pr_to_merge: ($events | time_to_merge(in_day)),
       first_proofs: first_proofs(in_day),
       reviews: reviews_of_items(in_day),
       tokens: tokens_of_items(in_day),
       accounts: accounts(in_day),
       finished: map(select(.finished != null and (.finished.ts | in_day))
         | {task, start, at: .finished.ts, type: .finished.type})}
    end;

def skills_of($run):
  try fromjson catch null
  | if $run.type | matches("^reviewer@v") then {review: true}
    elif type == "object" and .worker == $run.task and (.at | amount) and .at >= ($run.start // 0) and .at <= $run.at then
      if .type == "proof" then {review: true}
      elif (.skills_used | type == "array" and all(name)) and ($run.type | worker_type) then {type: $run.type, skills: (.skills_used | unique)}
      else null end
    else null end;

def skill_values:
  {types: (map(values | select(.review | not)) | group_by(.type) | map({key: .[0].type, value: (map(.skills[]) | tally)}) | from_entries),
   reviews: (map(values | select(.review)) | length),
   missing: (map(select(. == null)) | length)};

def decision_values($end):
  [.items[] | select(.held == true and .status == "open")]
  | map(.hold_set | if type == "string" then fromdateiso8601 else null end)
  | {missing: (map(select(. == null)) | length), ages: map(select(. != null and . < $end) | $end - .)}
  | {open: (.ages | length), oldest: (.ages | max), missing};

def median:
  sort | if length % 2 == 1 then .[length / 2 | floor] else (.[length / 2 - 1] + .[length / 2]) / 2 end;
def duration: (. / 60 | floor) as $minutes | "\($minutes / 60 | floor) h \($minutes % 60) min";
def minutes: . / 60 | floor;
def tenth: . * 10 | floor / 10;
def joined($separator): join($separator);

def note_values($day_seconds):
  . as $homes
  | def counts($key): [$homes[] | .count[$key]? | values];
    def line($key; body; $why):
      counts($key) as $counts
      | "\($counts | body // "unknown - \($why)"); no value: \(($homes | length) - ($counts | length)) homes, \([$counts[] | objects | .missing? | numbers] | add // 0) records";
    def all_seconds: map(.seconds[]);
    ([$homes[] | select(.count.record_started? == true)] | length) as $started
  | (if $started == 0 then "" else "; the event record of \($started) homes started during this day" end) as $part_of_day
  | {
    uptime: (([$homes[] | .home as $home | .count.agents? | values | to_entries[]
        | {name: (if $home == "" then .key else "\($home)/\(.key)" end)} + .value]) as $agents
      | line("agents";
          if $agents | any(.up + .absent + .unreachable > 0) then
            $agents | sort_by(.name) | map(. as $agent | (.up + .absent + .unreachable) as $measured
              | "\(.name): \(if $measured == 0 then "unknown" else "\($agent.up * 100 / $measured | tenth)% up" end), minutes: up \(.up | minutes), absent \(.absent | minutes), unreachable \(.unreachable | minutes), planned \(.planned | minutes), not measured \($day_seconds - $measured - .planned | minutes)")
            | joined("; ")
          else null end;
          "no agent was measured on this day")),
    machines: line("machines";
      if . == [] then null
      else add | machines_joined
        | map("\(.name): lowest memory \(.memory) MB, highest load \(.load) of \(.cores) cores, lowest disk \(.disk) MB") | joined("; ")
      end;
      "no machine was measured on this day"),
    early_stops_and_refused_starts:
      "early stops: \(line("early_stops"; if . == [] then null else add end; "no home has an event record")); refused starts: \(line("refused_starts"; if . == [] then null else add end; "no home records refused starts"))\($part_of_day)",
    order_to_result: (line("order_to_result";
      all_seconds | if . == [] then null else "median \(median | duration) of \(length) tasks" end;
      "no task had a first result on this day") + $part_of_day),
    accepted_at_first_proof: (line("first_proofs";
      (map(.total) | add // 0) as $total | if $total == 0 then null else "\(map(.accepted) | add) of \($total)" end;
      "no first proof with a verdict on this day") + $part_of_day),
    reviews_for_each_item: (line("reviews";
      map(.counts[]) | if . == [] then null else "average \(add / length | tenth) for \(length) items" end;
      "no review of an item ended on this day") + $part_of_day),
    waiting_for_the_user: line("decisions";
      (map(.open) | add // 0) as $open
      | if $open > 0 then "\($open) open decisions, the oldest \(map(.oldest | values) | max | duration)"
        elif . == [] or any(.missing > 0) then null
        else "0 open decisions" end;
      if any((.count.decisions.missing? // 0) > 0) then "no open decision has a date" else "no home gave its open decisions of this day" end),
    pr_open_to_merge: (line("pr_to_merge";
      all_seconds | if . == [] then null else "median \(median | duration) of \(length) merges" end;
      "no merge with a known start on this day") + $part_of_day),
    tokens_for_each_accepted_item: (line("tokens";
      map(.items[]) | if . == [] then null
        else length as $items
        | def average(value): map(value) | add / $items | floor;
          "average for \($items) items: input \(average(.input)), output \(average(.output)), cache read \(average(.cache_read)), cache write \(average(.cache_write))"
        end;
      "no accepted item has a complete token count") + $part_of_day),
    work_account_part: (line("accounts";
      (map(.total) | add // 0) as $total
      | (reduce (.[] | .labels | to_entries[]) as $label ({}; .[$label.key] += $label.value)) as $labels
      | if $labels == {} then null
        else ["work \($labels.work // 0) of \($total) work tasks"] + ($labels | del(.work) | to_entries | map("\(.key) \(.value)")) | joined(", ")
        end;
      if map(.count.accounts.total? // 0) | add > 0 then "no work task has an account label" else "no work task ended on this day" end) + $part_of_day),
    skills_for_each_type: (line("skills";
      map(.types | to_entries[]) | group_by(.key)
      | if . == [] then null
        else map("\(.[0].key): \(map(.value | to_entries[]) | group_by(.key) | map("\(.[0].key) \(map(.value) | add)") | if . == [] then "no skill opened" else joined(", ") end)")
          | joined("; ")
        end;
      "no result with its skills and type on this day")
      + ([$homes[] | .count.skills.reviews? // 0] | add // 0 | if . == 0 then "" else "; \(.) reviews have no source for their skills" end)
      + $part_of_day),
    user_corrections: "unknown - no item has a field for corrections"
  }
  | to_entries[] | "\(.key)=\(.value | gsub("[[:cntrl:]]"; " "))";
