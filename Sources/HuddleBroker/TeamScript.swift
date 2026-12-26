import Foundation

/// How far back the records of the teams go, and how many of the newest are read for each team.
private let recordMinutes = 24 * 60
private let mostRecords = 400
let mostOfTheTeams = 1 << 20

/// Plain sh, for macOS and Linux. Prints one line for each fact, for `TeamReport.parse`, and only reads. A team is a
/// folder up to three levels below the root with members in `.claude/agents`. A git worktree holds a copy of them and is
/// no team of its own.
///
/// Every line starts with a word and a tab, or with `|`, so none can be taken for the mark that follows them all. The
/// last one is `end`. Without it something was cut off. It runs in the folder that holds the transcripts.
func teamScript(root: String) -> String {
  """
  teams() {
    projects=$(pwd -P)
    cd \(shellPath(root)) 2>/dev/null || return
    root=$(pwd -P)
    if stat -c %Y / >/dev/null 2>&1; then gnu=1; else gnu=; fi
    printf 'now\\t%s\\nroot\\t%s\\n' "$(date +%s)" "$root"
    { echo .; find . -maxdepth 4 '(' -name node_modules -o -name Library ')' -prune -o \\
      -type d -name .claude -print -prune -o -name '.?*' -prune | sed 's#/\\.claude$##' | grep -v '^\\.$' | sort; } |
    while IFS= read -r team; do
      up=$team
      while [ "$up" != . ]; do
        grep -q /worktrees/ "$up/.git" 2>/dev/null && continue 2
        up=${up%/*}
      done
      if [ "$team" = . ]; then full=$root; else
        full=$root/${team#./}
        ls "$team"/.claude/agents/*.md >/dev/null 2>&1 || continue
      fi
      printf 'team\\t%s\\n' "${team#./}"
      [ "$team" = . ] || LC_ALL=C awk '
        FNR == 1 { name = FILENAME; sub(/.*\\//, "", name); print "member\\t" name; inside = /^---[ \\t\\r]*$/; next }
        /^---/ { inside = 0 }
        inside && FNR < 80 { sub(/\\r$/, ""); print "|" substr($0, 1, 2000) }
      ' "$team"/.claude/agents/*.md </dev/null
      key=$(printf %s "$full" | LC_ALL=en_US.UTF-8 sed 's/[^A-Za-z0-9]/-/g')
      for project in "$projects/$key" "$projects/$key"--claude-worktrees-*; do
        [ -d "$project" ] || continue
        cd "$project" || continue
        if [ "$gnu" ]; then find . -name '*.jsonl' -mmin -\(recordMinutes) -exec stat -c '%Y %n' {} +
        else find . -name '*.jsonl' -mmin -\(recordMinutes) -exec stat -f '%m %N' {} +; fi </dev/null |
          sort -rn | head -n \(mostRecords) | LC_ALL=C awk '
          { path = substr($0, length($1) + 2); parts = split(path, part, "/"); name = part[parts]; sub(/\\.jsonl$/, "", name) }
          name == "journal" {
            while ((getline line < path) > 0)
              if (line ~ /"type":"result"/ && match(line, /"agentId":"[A-Za-z0-9]+"/))
                print "result\\t" substr(line, RSTART + 11, RLENGTH - 12)
            close(path); next
          }
          part[3] == "subagents" && name ~ /^agent-/ {
            file = path; sub(/\\.jsonl$/, ".meta.json", file); meta = ""; getline meta < file; close(file)
            line = ""; getline line < path; close(path)
            start = match(line, /"timestamp":"[^"]*"/) ? substr(line, RSTART + 13, RLENGTH - 14) : "-"
            print "record\\t" $1 "\\t" start "\\t" part[2] "\\t" substr(name, 7) "\\t" \\
              (part[4] == "workflows" ? "workflow" : "direct") "\\t" substr(meta, 1, 4000)
            next
          }
          parts == 2 { print "session\\t" $1 "\\t" name }'
        cd "$root" || return
      done
    done
    echo end
  }
  (teams </dev/null) | head -c \(mostOfTheTeams)
  echo

  """
}

/// In single quotes nothing means anything to sh, so this holds for every path. `~` stands for the home folder there.
private func shellPath(_ path: String) -> String {
  func quoted(_ text: String) -> String { "'" + text.replacing("'", with: #"'\''"#) + "'" }
  return path.hasPrefix("~/") ? "\"$HOME\"/" + quoted(String(path.dropFirst(2))) : quoted(path)
}
