import Foundation

/// How far back the records of the teams go, and how many of the newest are read for each team.
private let recordMinutes = 24 * 60
private let mostRecords = 400
let mostOfTheTeams = 1 << 20

/// Plain sh, for macOS and Linux. Prints one line for each fact, for `TeamReport.parse`, and only reads. It runs in the
/// folder that holds the transcripts, with what `claude agents` said in `$list`.
///
/// A team is a folder up to three levels below the root with members in `.claude/agents`. A git worktree holds a copy of
/// them and is no team of its own. The last line is `end`. Without it something was cut off or went wrong.
///
/// Claude names the folder of a project after its path and turns every sign but letters and digits into a dash, so two
/// teams can share one. That is why a record comes with the folder its session ran in.
func teamScript(root: String) -> String {
  """
  teams() {
    projects=$(pwd -P)
    if stat -c %Y / >/dev/null 2>&1; then gnu=1; else gnu=; fi
    written() { if [ "$gnu" ]; then xargs stat -c '%Y %n'; else xargs stat -f '%m %N'; fi; }
    printf 'now\\t%s\\n' "$(date +%s)"
    printf '%s\\n' "$list" | tr ',{' '\\n\\n' | sed -n 's/^.*"sessionId": *"\\([A-Za-z0-9-]*\\)".*$/\\1/p' | head -n 200 |
      while IFS= read -r id; do
        for file in ./*/"$id.jsonl"; do [ -f "$file" ] && printf '%s\\n' "$file"; done
      done | written 2>/dev/null | sed -n 's#^\\([0-9]*\\) .*/\\([^/]*\\)\\.jsonl$#session\t\\1\t\\2#p'
    cd \(shellPath(root)) 2>/dev/null || return
    # Not the one of sh, which keeps upper and lower case as they were typed.
    root=$(/bin/pwd -P) || return
    printf 'root\\t%s\\n' "$root"
    utf=en_US.UTF-8
    [ "$(printf '\\303\\251' | LC_ALL=$utf sed 's/[^A-Za-z0-9]/-/g')" = - ] || utf=C.UTF-8
    find . -maxdepth 4 '(' -name node_modules -o -name Library ')' -prune -o \\
      -type d -name .claude -print -prune -o -name '.?*' -prune | sed 's#/\\.claude$##' | grep -v '^\\.$' | sort |
    while IFS= read -r team; do
      up=$team
      while [ "$up" != . ]; do
        grep -q /worktrees/ "$up/.git" 2>/dev/null && continue 2
        up=${up%/*}
      done
      # One that cannot be opened would end awk before the others had their turn.
      set --
      for file in "$team"/.claude/agents/*.md; do
        if [ -f "$file" ] && [ -r "$file" ]; then set -- "$@" "$file"; fi
      done
      [ $# -gt 0 ] || continue
      key=$(printf %s "$root/${team#./}" | LC_ALL=$utf sed 's/[^A-Za-z0-9]/-/g')
      printf 'team\\t%s\\t%s\\n' "$key" "${team#./}"
      LC_ALL=C awk '
        FNR == 1 { print "member"; inside = /^---[ \\t\\r]*$/; next }
        /^---/ { inside = 0 }
        inside && FNR < 80 { sub(/\\r$/, ""); print "|" substr($0, 1, 2000) }
      ' "$@" </dev/null
      for project in "$projects/$key" "$projects/$key"--claude-worktrees-*; do
        [ -d "$project" ] || continue
        cd "$project" || exit 1
        find . -path './*/subagents/*' -name '*.jsonl' -mmin -\(recordMinutes) </dev/null | written 2>/dev/null |
          sort -rn | head -n \(mostRecords) | LC_ALL=C awk '
          function text(line, key,  start) {
            if (!match(line, "\\"" key "\\":\\"[^\\"]*\\"")) return "-"
            return substr(line, RSTART + length(key) + 4, RLENGTH - length(key) - 5)
          }
          { path = substr($0, length($1) + 2); parts = split(path, part, "/"); name = part[parts]; sub(/\\.jsonl$/, "", name) }
          name == "journal" {
            while ((getline line < path) > 0)
              if (line ~ /"type":"result"/ && text(line, "agentId") != "-") print "result\\t" text(line, "agentId")
            close(path); next
          }
          name ~ /^agent-/ {
            file = path; sub(/\\.jsonl$/, ".meta.json", file); meta = ""; getline meta < file; close(file)
            line = ""; getline line < path; close(path)
            print "record\\t" $1 "\\t" text(line, "timestamp") "\\t" part[2] "\\t" substr(name, 7) "\\t" \\
              (part[4] == "workflows" ? "workflow" : "direct") "\\t" text(line, "cwd") "\\t" substr(meta, 1, 4000)
          }'
        cd "$root" || exit 1
      done
    done && echo end
  }
  (teams </dev/null) | head -c \(mostOfTheTeams)

  """
}

/// In single quotes nothing means anything to sh, so this holds for every path. `~` stands for the home folder there.
private func shellPath(_ path: String) -> String {
  func quoted(_ text: String) -> String { "'" + text.replacing("'", with: #"'\''"#) + "'" }
  return path.hasPrefix("~/") ? "\"$HOME\"/" + quoted(String(path.dropFirst(2))) : quoted(path)
}
