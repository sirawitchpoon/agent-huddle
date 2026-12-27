import Foundation

/// How many of the newest records are read, and how much of them. What is older is left out, because a part that is cut
/// off somewhere counts as none.
private let mostRecords = 4000
private let enoughRecords = 1 << 20
let mostOfTheTeams = 2 << 20
/// Stands on a line of its own before what `weekScript` prints. No other line is just this word.
private let weekMark = "week"
/// In minutes. The two parts overlap, because the week has to last until the next one is read, and work turns a day old
/// meanwhile.
private let (day, week, overlap) = (24 * 60, 7 * 24 * 60, 40)

/// Plain sh, for macOS and Linux. Prints one line for each fact, for `TeamReport.parse`, and only reads. It runs in the
/// folder that holds the transcripts, with what `claude agents` said in `$list`. Of the work it tells the last day.
///
/// A team is a folder up to three levels below the root with members in `.claude/agents`. A git worktree holds a copy of
/// them and is no team of its own. The last line is `end`. Without it something was cut off or went wrong.
///
/// The records of every folder below the root are read, because a session can also run in a folder below its team. Whose
/// they are is for `TeamReport` to say.
///
/// A file can be written anew long after the work in it, so the time of the last row counts, and that of the file only
/// where no row has one.
func teamScript(root: String) -> String {
  """
  \(recordScript(root: root))
  teams() {
    projects=$(pwd -P)
    # One clock for everything: whether a record or the mark of its end is a day old must not be told by two.
    now=$(date +%s)
    printf 'now\\t%s\\n' "$now"
    # Claude lists the newest last.
    rows "$(printf '%s\\n' "$list" | tr ',{' '\\n\\n' | sed -n 's/^.*"sessionId": *"\\([A-Za-z0-9-]*\\)".*$/\\1/p' | tail -n 200 |
      while IFS= read -r id; do
        for file in ./*/"$id.jsonl"; do [ -f "$file" ] && printf '%s\\n' "$file"; done
      done | written 2>/dev/null)" | sed -n 's#^\\(.*\t\\).*/\\([^/]*\\)\\.jsonl$#session\t\\1\\2#p'
    enter_root && ls . >/dev/null 2>&1 || return
    printf 'root\\t%s\\n' "$root"
    find . -maxdepth 4 '(' -name node_modules -o -name Library ')' -prune -o \\
      '(' -type d -o -type l ')' -name .claude -print -prune -o -name '.?*' -prune | sed 's#/\\.claude$##' | sort |
    while IFS= read -r team; do
      # The second half of a name with a line break in it starts in another way.
      case $team in ./?*) ;; *) continue ;; esac
      up=$team
      while [ "$up" != . ]; do
        grep -q /worktrees/ "$up/.git" 2>/dev/null && continue 2
        up=${up%/*}
      done
      # Claude looks into the folders below as well. A file that cannot be opened would end awk before the others had
      # their turn.
      files=$(find -L "$team/.claude/agents" -maxdepth 5 -name '*.md' -type f 2>/dev/null | sort)
      set -f
      IFS='
  '
      set --
      for file in $files; do
        if [ -f "$file" ] && [ -r "$file" ]; then set -- "$@" "$file"; fi
      done
      unset IFS
      set +f
      [ $# -gt 0 ] || continue
      printf 'team\\t%s\\n' "${team#./}"
      LC_ALL=C awk '
        FNR == 1 { print "member"; inside = /^---[ \\t\\r]*$/; next }
        /^---/ { inside = 0 }
        inside && FNR < 80 { sub(/\\r$/, ""); print "|" substr($0, 1, 2000) }
      ' "$@" </dev/null
    done || return
    cd "$projects" || return
    records $((now - \(day * 60))) -mmin -\(day + overlap) && echo end
  }
  (teams </dev/null) | head -c \(mostOfTheTeams)

  """
}

/// Plain sh as well. Prints the work of the rest of the last week, with `end` on the last line. It takes much longer than
/// the last day, hardly ever changes, and nothing that goes on today is told by it, so it comes last and only now and then.
func weekScript(root: String) -> String {
  """
  printf '\\n%s\\n' \(weekMark)
  week() {
    projects=$(pwd -P)
    enter_root && cd "$projects" || return
    # Every mark in here is an old one: work can go on until this is read the next time.
    records 9999999999 -mmin -\(week) -mmin +\(day - overlap) && echo end
  }
  (week </dev/null) | head -c \(mostOfTheTeams)

  """
}

/// The part of a reply before the week, and the week. That is nil when it did not arrive as a whole, and `isBegun` tells
/// whether everything before it did.
func todayAndWeek(_ reply: Data) -> (today: Data, isBegun: Bool, week: Data?) {
  guard let mark = reply.range(of: Data("\n\(weekMark)\n".utf8)) else { return (reply, false, nil) }
  // With the line break before it.
  let week = Data(reply[(mark.upperBound - 1)...])
  return (Data(reply[..<mark.lowerBound]), true, week.suffix(5) == Data("\nend\n".utf8) ? week : nil)
}

/// What the day and the week have in common.
private func recordScript(root: String) -> String {
  """
  # Without the zero bytes a single quote in one name would make xargs give up on all of them.
  each() { tr '\\n' '\\0' | xargs -0 "$@"; }
  if stat -c %Y / >/dev/null 2>&1; then written() { each stat -c '%Y %n'; }; else written() { each stat -f '%m %N'; }; fi
  # From lines `<time of the file> <path>` to `<time of the file> <time of the last row> <path>`, with tabs. The empty
  # file makes tail say which file each part is from, also when there is only one.
  rows() {
    { printf '%s\\n' "$1" | sed 's/^[0-9]* //' | each tail -c 3000 /dev/null 2>/dev/null; printf '\\n==> list <==\\n%s\\n' "$1"; } |
      LC_ALL=C awk '
      /^==> .* <==$/ { file = $2; next }
      file == "list" { if (NF == 2) print $1 "\\t" (($2 in last) ? last[$2] : "-") "\\t" $2; next }
      { while (match($0, /"timestamp":"2[-0-9]*T[0-9:.]*Z"/)) {
          last[file] = substr($0, RSTART + 13, RLENGTH - 14); $0 = substr($0, RSTART + RLENGTH) } }'
  }
  # From lines `<time> <path>`, the newest first. The meta file of work that has a transcript says nothing of its own.
  one_each() {
    LC_ALL=C awk '{ name = $2 }
      sub(/\\.jsonl$/, "", name) { seen[name]; print; next }
      sub(/\\.meta\\.json$/, "", name) && (name in seen) { next }
      { print }'
  }
  enter_root() {
    cd \(shellPath(root)) 2>/dev/null || return
    # Not the one of sh, which keeps upper and lower case as they were typed.
    root=$(/bin/pwd -P)
  }
  # The work in the files that find gives for the rest of the arguments. A mark from before the first one is an old one.
  records() {
    day=$1
    shift
    files="$*"
    # Claude names the folder of a project after its path, with a dash for every sign that is no letter or digit. A Mac
    # can keep an accent as a sign of its own, and Claude puts the two together first.
    if [ "$(printf e | iconv -f UTF-8-MAC -t UTF-8 2>/dev/null)" = e ]; then whole() { iconv -f UTF-8-MAC -t UTF-8; }; else whole() { cat; }; fi
    utf=en_US.UTF-8
    [ "$(printf '\\303\\251' | LC_ALL=$utf sed 's/[^A-Za-z0-9]/-/g')" = - ] || utf=C.UTF-8
    key=$(printf %s "$root" | whole | LC_ALL=$utf sed 's/[^A-Za-z0-9]/-/g')
    set --
    for project in "./$key" "./$key"-*; do [ -d "$project" ] && set -- "$@" "$project"; done
    [ $# -gt 0 ] || return 0
    rows "$(find "$@" -path '*/subagents/*' '(' -name '*.jsonl' -o -name 'agent-*.meta.json' ')' $files 2>/dev/null |
      written 2>/dev/null | sort -rn | one_each | head -n \(mostRecords))" | LC_ALL=C awk -F '\\t' -v day="$day" '
      function say(line) { said += length(line); print line }
      function text(line, key) {
        if (!match(line, "\\"" key "\\":\\"[^\\"]*\\"")) return "-"
        return substr(line, RSTART + length(key) + 4, RLENGTH - length(key) - 5)
      }
      function record(file, last, first, name,  meta, where) {
        meta = ""; getline meta < (name ".meta.json"); close(name ".meta.json")
        where = (part[5] == "workflows" ? "workflow" : "direct")
        say("record\\t" $1 "\\t" last "\\t" text(first, "timestamp") "\\t" part[2] "\\t" part[3] "\\t" substr(file, 7) "\\t" where \\
          "\\t" text(first, "cwd") "\\t" substr(meta, 1, 1500))
      }
      said > \(enoughRecords) || NR == \(mostRecords) { print "cut"; exit }
      { parts = split($3, part, "/"); file = part[parts]; line = ""; age = ($1 < day ? "-before" : "") }
      part[4] != "subagents" { next }
      file == "journal.jsonl" {
        while ((getline line < $3) > 0)
          if (line ~ /^[{]"type":"failed"/) say("failed" age "\\t" text(line, "agentId"))
          else if (line ~ /"type":"result"/) say("finished" age "\\t" text(line, "agentId"))
        close($3); next
      }
      file ~ /^agent-.*\\.jsonl$/ {
        getline line < $3; close($3); name = $3; sub(/\\.jsonl$/, "", name); sub(/\\.jsonl$/, "", file)
        record(file, $2, line, name); next
      }
      # After /clear the work goes on under the new session, and there this file is all there is until the next row.
      file ~ /^agent-.*\\.meta\\.json$/ {
        name = $3; sub(/\\.meta\\.json$/, "", name); sub(/\\.meta\\.json$/, "", file)
        if ((getline line < (name ".jsonl")) < 0) record(file, "-", "", name)
        close(name ".jsonl")
      }'
  }
  """
}

/// In single quotes nothing means anything to sh, so this holds for every path. `~` stands for the home folder there.
private func shellPath(_ path: String) -> String {
  func quoted(_ text: String) -> String { "'" + text.replacing("'", with: #"'\''"#) + "'" }
  if path == "~" { return "\"$HOME\"" }
  return path.hasPrefix("~/") ? "\"$HOME\"/" + quoted(String(path.dropFirst(2))) : quoted(path)
}
