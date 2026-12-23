def shown: tojson | .[1:-1];
def one_of($values): . as $value | any($values[]; . == $value);
def matches($pattern): type == "string" and test($pattern);
def task_name: matches("^[A-Za-z0-9][A-Za-z0-9._-]*\\z");
def type_name: matches("^[a-z][a-z-]*@v[1-9][0-9]*\\z");
def text: matches("\\S");
def clean: test("[[:cntrl:]\\x{061C}\\x{200E}\\x{200F}\\x{2028}-\\x{202E}\\x{2066}-\\x{2069}]") | not;
def one_line: text and clean;
def key_name: matches("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\\z");
def run_name: key_name;
def status_note($contract):
  if .type == "proof" and ($contract | has("examines")) then "proof \(.verdict): \(.summary)" else .summary end;
def host_name: matches("^([A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?|[0-9A-Fa-f]*:[0-9A-Fa-f:.]*)\\z");
def host_list: type == "array" and all(.[]; host_name);
def integer_from($least): type == "number" and . == floor and . >= $least;

def need($at; $name; check; $reason):
  if has($name) | not then "\($at).\($name): is necessary"
  elif .[$name] | check then empty
  else "\($at).\($name): \($reason)"
  end;

def may($at; $name; check; $reason):
  select(has($name)) | need($at; $name; check; $reason);

def only($at; $names):
  (keys_unsorted - $names)[] | "\($at).\(tojson): is not a field";

def single: if length == 1 then .[0] else "" end;

def report:
  if . == [] then empty
  else map(. + "\n") | add | halt_error(1)
  end;

def has_email:
  [match("[^\\s@]@((?:[\\p{L}\\p{N}_-]+\\.)+[\\p{L}\\p{N}_-]+)"; "g").captures[0].string
    | split(".") | last | test("\\p{L}")]
  | any;

def lesson_problems($at):
  def lesson_text: one_line and length <= 200 and (has_email | not);
  def lesson_evidence:
    one_line and length <= 500 and (test("\\s") | not) and (has_email | not)
    and (test("^https://[^/?#@]+([/?#]|\\z)")
      or (test("^([/~]|[A-Za-z][A-Za-z0-9+.-]*:)|(^|/)\\.\\.(/|\\z)") | not));
  if . == "none" then empty
  elif type != "object" then "\($at): must be none or an object with text and evidence"
  else
    only($at; ["text", "evidence"]),
    need($at; "text"; lesson_text;
      "must be one line of 200 characters at most, without control or direction characters or an email address"),
    need($at; "evidence"; lesson_evidence;
      "must be an https URL or a path in the data folder, 500 characters at most, without space, .., or an email address")
  end;
