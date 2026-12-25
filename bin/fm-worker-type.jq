include "fm-form" {search: "./"};

def type_folder_name: matches("^[a-z][a-z-]*\\z");
def skill_name: matches("^[a-z0-9][a-z0-9-]*\\z");
def tool_name: matches("^[A-Z][A-Za-z]*\\z");
def plugin_name: matches("^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*\\z");
def event_name: matches("^[A-Za-z]+\\z");
def absolute_path: one_line and startswith("/");
def plugin_cache: "/plugins/+cache(?![A-Za-z0-9_-])";
def list_of(check): type == "array" and all(.[]; check);
def some(check): list_of(check) and length > 0;

def skill_problems:
  .key as $index
  | .value
  | "type.skills[\($index)]" as $at
  | if type != "object" then "\($at): must be an object"
    else
      only($at; ["name", "from", "open", "required"]),
      need($at; "name"; skill_name; "is not a skill name"),
      need($at; "from"; one_of(["repo", "home"]); "must be repo or home"),
      need($at; "open"; one_of(["first", "ui", "end", "any"]); "must be first, ui, end, or any"),
      need($at; "required"; type == "boolean"; "must be true or false")
    end;

def type_problems($folder):
  if type != "object" then "type: must be an object"
  else
    only("type"; ["schema", "name", "version", "model", "effort", "delivery", "skills", "tools", "hooks", "limits"]),
    need("type"; "schema"; . == "fm-worker-type.v1"; "must be fm-worker-type.v1"),
    need("type"; "name"; type_folder_name and . == $folder; "must be the name of the folder, from lowercase letters and hyphens"),
    need("type"; "version"; integer_from(1); "must be an integer from 1"),
    need("type"; "model"; one_line; "must be one line of text, without control or direction characters"),
    need("type"; "effort"; one_of(["low", "medium", "high", "xhigh"]); "must be low, medium, high, or xhigh"),
    need("type"; "delivery"; some(one_of(["pr", "branch", "document", "page"])); "must give one or more of pr, branch, document, and page"),
    need("type"; "skills"; type == "array"; "must be a list"),
    (.skills | arrays
      | (to_entries[] | skill_problems),
        (map(objects | select(.open | one_of(["first", "ui", "any"])))
          | select(length > 3)
          | "type.skills: three at most can have a value of open different from end")),
    need("type"; "tools"; some(tool_name); "must give one or more names of built-in tools"),
    (.tools | arrays | select(any(.[]; . == "Agent")) | "type.tools: Agent is not permitted"),
    need("type"; "hooks"; list_of(one_of(["skill-gate", "commit-check"])); "must be a list from skill-gate and commit-check"),
    need("type"; "limits"; type == "object"; "must be an object"),
    (.limits | objects
      | only("type.limits"; ["write", "forbidden"]),
        need("type.limits"; "write"; list_of(one_of(["task", "copy"])) and any(.[]; . == "task"); "must give task, and optionally copy"),
        need("type.limits"; "forbidden"; list_of(one_line); "must be a list of texts, each one line, without control or direction characters"))
  end;

def hook_texts: .. | strings, (objects | keys_unsorted[]);

def hook_problems($at; $banned; $why):
  if type != "object" then "\($at): must be an object"
  else
    need($at; "type"; one_line; "must be one line of text, without control or direction characters"),
    (select(all(del(.type) | hook_texts; gsub("[\n\r\t]"; "") | clean) | not)
      | "\($at): has a control or direction character"),
    (select($banned != null and any(hook_texts; test($banned))) | "\($at): \($why)")
  end;

def group_problems($at; $banned; $why):
  if type != "object" then "\($at): must be an object"
  else
    only($at; ["matcher", "hooks"]),
    may($at; "matcher"; type == "string" and clean; "must be one line, without control or direction characters"),
    need($at; "hooks"; type == "array" and length > 0; "needs one or more hooks"),
    (.hooks | arrays | to_entries[]
      | "\($at).hooks[\(.key)]" as $hook
      | .value
      | hook_problems($hook; $banned; $why))
  end;

def event_problems($at; $banned; $why):
  if type != "object" then "\($at): must be an object"
  else
    to_entries[]
    | "\($at).\(.key | shown)" as $event
    | if .key | event_name | not then "\($event): is not an event name"
      elif .value | type != "array" then "\($event): must be a list"
      else
        .value | to_entries[]
        | "\($event)[\(.key)]" as $group
        | .value
        | group_problems($group; $banned; $why)
      end
  end;

def plugin_hook_problems:
  to_entries[]
  | "home.claude.pluginHooks[\(.key | tojson)]" as $at
  | if .key | plugin_name | not then "\($at): is not a name@source"
    else
      .value
      | event_problems($at; "CLAUDE_PLUGIN_(?!ROOT(?![A-Za-z0-9_]))|\\$\\{user_config\\.|\(plugin_cache)"; "only CLAUDE_PLUGIN_ROOT is permitted as a plugin variable or a plugin folder")
    end;

def claude_problems:
  only("home.claude"; ["hooks", "pluginHooks", "permissions"]),
  (select(has("hooks")) | .hooks
    | event_problems("home.claude.hooks"; "CLAUDE_PLUGIN_|\(plugin_cache)"; "names a plugin folder, so it must be in pluginHooks")),
  may("home.claude"; "pluginHooks", "permissions"; type == "object"; "must be an object"),
  (.pluginHooks | objects | plugin_hook_problems),
  (.permissions | objects
    | only("home.claude.permissions"; ["deny"]),
      may("home.claude.permissions"; "deny"; list_of(one_line); "must be a list of texts, each one line, without control or direction characters"));

def dropped_problems:
  only("home.dropped"; ["hooks", "plugins", "preToolUse", "env"]),
  may("home.dropped"; "env"; list_of(one_line); "must be a list of texts, each one line, without control or direction characters"),
  (select(has("hooks")) | .hooks | event_problems("home.dropped.hooks"; null; null),
    (objects | select(has("PreToolUse")) | "home.dropped.hooks.PreToolUse: name the hook in home.dropped.preToolUse")),
  may("home.dropped"; "preToolUse"; list_of(one_line); "must be a list of texts, each one line, without control or direction characters"),
  may("home.dropped"; "plugins"; list_of(plugin_name); "must be a list of name@source");

def kept_plugin_problems:
  ([.claude | objects | .pluginHooks | objects | keys[] | select(plugin_name)]
    - [.dropped | objects | .plugins | arrays | .[]])[]
  | "home.dropped.plugins: must also name \(.)";

def home_problems:
  if type != "object" then "home: must be an object"
  else
    only("home"; ["schema", "skills", "rules", "claude", "dropped", "systemLimit"]),
    need("home"; "schema"; . == "fm-worker-home.v1"; "must be fm-worker-home.v1"),
    may("home"; "skills", "claude", "dropped", "systemLimit"; type == "object"; "must be an object"),
    (.systemLimit | objects
      | only("home.systemLimit"; ["write"]),
        need("home.systemLimit"; "write"; list_of(absolute_path);
          "must be a list of absolute paths, each one line, without control or direction characters")),
    (.skills | objects | to_entries[]
      | "home.skills.\(.key | shown)" as $at
      | if .key | skill_name | not then "\($at): is not a skill name"
        elif .value | absolute_path then empty
        else "\($at): must be an absolute path, on one line, without control or direction characters"
        end),
    may("home"; "rules"; list_of(absolute_path); "must be a list of absolute paths, each one line, without control or direction characters"),
    (.claude | objects | claude_problems),
    (.dropped | objects | dropped_problems),
    kept_plugin_problems
  end;

$ARGS.named as $input
| [if $input.type != null and $input.home != null then "input: give a type or a home, not the two"
   elif $input.type != null then $input.type | single | type_problems($input.folder)
   else $input.home // [] | single | home_problems
   end]
| report
