#!/usr/bin/env bash
# PreToolUse hook for read-only repo agents (role review/spec): deny every Bash
# command that is not provably read-only. Wired in the agent's own frontmatter
# (`hooks:`), so it binds only that agent, never the main session.
#
# Contract (the reverse of jjstack's allow-readonly-bash.sh, whose parsing it reuses):
#   exit 0, no output                 -> provably read-only: the normal permission flow decides
#   stdout JSON permissionDecision=deny -> blocked, with the reason the agent sees
# Every uncertain path denies. A probe that runs code goes to the verify role as
# NEEDS-EXECUTION instead.

set -uo pipefail

verdict=
deny() {
  verdict=deny
  local reason="readonly-bash-guard: $1. This agent is read-only: run plain-word commands from where you start and name SHAs (no cd, git -C or git -c); attach every flag's value (git log -SosmSafe, --format=%h) and give git grep its pattern as a plain word; read a merge with git show -c <merge> -- :/<path> (--remerge-diff and --cc are refused); write anything else as a NEEDS-EXECUTION item for the verify role."
  if [ -x /usr/bin/jq ] && /usr/bin/jq -n --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'; then
    exit 0
  fi
  printf '%s\n' "$reason" >&2; exit 2
}
allow() { verdict=allow; exit 0; }
# Claude Code lets a call through when its hook exits 1 with no output, so every exit that is not
# allow or deny (an unbound variable under set -u, a builtin failing) must deny.
trap '[ -n "$verdict" ] || deny "unexpected failure, nothing was proven"' EXIT

[ -x /usr/bin/jq ] || deny "jq missing, cannot read the command"
raw=$(cat) || deny "no hook input"
cmd=$(printf '%s' "$raw" | /usr/bin/jq -r '.tool_input.command // empty' 2>/dev/null) || deny "unreadable hook input"
[ -n "$cmd" ] || deny "empty command"
# bash 3.2's substitutions are quadratic: 30 KB of ls| took 169 s, past the hook timeout, and a
# timed-out hook lets the call through. Refuse before any parsing.
[ "${#cmd}" -le 2000 ] || deny "command longer than 2000 characters"

# One narrow exception: grep and git show|log|blame|diff may carry single-quoted arguments, for a
# reviewer that has no Grep tool. Each '...' span becomes the plain word Q, and the checks below then
# run on the result, so a quote can hide nothing they look at. The command must be one segment (no
# ; & | or newline outside the spans), hold no " \ $ ` < > anywhere, and no span may start with -
# or hold a %G placeholder, and it must be a whole word or the value after --flag= or -S/-G, never
# joined to other text (a flag or gpg call must stay visible as a word).
case "$cmd" in
  *"'"*)
    case "$cmd" in
      *'$'*|*'`'*|*'"'*|*'\'*|*'<'*|*'>'*|*$'\n'*) ;;
      *)
        rest=$cmd; plain=; spans_ok=1
        while [[ $rest =~ ^([^\']*)\'([^\']*)\'(.*)$ ]]; do
          pre=${BASH_REMATCH[1]}
          span=${BASH_REMATCH[2]}
          rest=${BASH_REMATCH[3]}
          # The shell joins a quote to the text beside it (''--output=x is --output=x), so a span
          # stands alone between spaces or starts the command, or is the value after --flag= or -S/-G.
          lastw=${pre##* }
          if [ -z "$span" ]; then spans_ok=
          elif [ -z "$pre" ] && [ -n "$plain" ]; then spans_ok=
          elif [ -n "$pre" ] && [ "$lastw" != "" ]; then
            [[ $lastw =~ ^(--[A-Za-z-]+=|-S|-G)$ ]] || spans_ok=
          fi
          case "$rest" in ''|' '*) ;; *) spans_ok= ;; esac
          plain+="${pre}Q"
          case "$span" in -*|*%G*|*%+G*|*%-G*) spans_ok= ;; esac
        done
        plain+=$rest
        case "$plain" in *"'"*|*';'*|*'&'*|*'|'*) spans_ok= ;; esac
        case "$plain" in
          grep\ *|'git show '*|'git log '*|'git blame '*|'git diff '*) ;;
          *) spans_ok= ;;
        esac
        [ -n "$spans_ok" ] && cmd=$plain ;;
    esac ;;
esac

# A reviewer needs no variables, loops, escapes, quotes or globs. Denying them outright closes the
# parser differentials a text check cannot follow (a loop variable becoming a flag, `--out\put`,
# a quoted `"-- "` the guard would split into a bare `--`). Reviewers search with the Grep tool.
case "$cmd" in
  *'$'*|*'`'*)            deny "variable or substitution" ;;
  *'>'*|*'<'*)            deny "redirect or heredoc" ;;
  *'\'*)                  deny "backslash" ;;
  *"'"*|*'"'*)            deny "quote" ;;
  *'*'*|*'?'*|*'['*|*']'*|*'{'*|*'}'*) deny "glob or brace" ;;
esac

norm=${cmd//&&/;}
norm=${norm//||/;}
case "$norm" in *'&'*) deny "background job or fd duplication" ;; esac
norm=${norm//|/;}
norm=${norm//$'\n'/;}

# A whitelist, not a list of known-bad characters: `cat () ( touch x ); cat` defined a function
# named cat that passed the first-word check. Past this line only these characters and the ;
# that &&, ||, | and newline became remain. ~ only inside a word (HEAD~1): bash expands it at a
# word's start and after = or :. C locale, so A-Z is ASCII only.
bad='[^A-Za-z0-9_./:=,+@%^~ ;-]'
tilde='(^|[ ;=:])~'
LC_ALL=C
[[ $norm =~ $bad ]] && deny "character outside the guard's whitelist: ${BASH_REMATCH[0]}"
[[ $norm =~ $tilde ]] && deny "tilde expansion"

# Options that write a file or run a program are refused as any word, after -- included, so no
# reading of which word is a flag, a value or a path lets one through. Long forms by prefix: git
# accepts any unambiguous abbreviation (--outp, --open).
# The Bash tool can run the command under zsh, not bash. There EQUALS expands a word-initial = (=ls
# becomes the path of ls), and with EXTENDED_GLOB ^ and ~ are glob operators: ^x expands to every file
# but x, so a file named --output=/tmp/x in the reviewed tree becomes an option. ^ and ~ pass only as
# a revision suffix (HEAD^2, abc~1), alone or as one end of a range (main..HEAD~1).
rev='[A-Za-z0-9_./-]*[A-Za-z0-9_]([~^][0-9]*)*'
# git show HEAD~1:src/a.ts: a path after one : holds no ~ or ^, which zsh could glob.
revword="^${rev}(\.\.\.?${rev})?(:[A-Za-z0-9_./,+@%=-]*)?\$"
read -r -a words <<< "${norm//;/ }"
for x in ${words[@]+"${words[@]}"}; do
  case "$x" in *'^'*|*'~'*) [[ $x =~ $revword ]] || deny "^ or ~ outside a revision suffix, which zsh can glob: $x" ;; esac
  case "$x" in
    =*) deny "word-initial =, which zsh expands to a command's path: $x" ;;
    --ou*|--op*|--ext*|--te*) deny "option that writes a file or runs a program: $x" ;;
    # A %G placeholder in --format or --pretty verifies the signature, which runs gpg.program.
    # git also takes %+G and %-G.
    *%G*|*%+G*|*%-G*) deny "signature placeholder, it runs gpg: $x" ;;
    --*) ;;
    -*O*) deny "option that writes a file or runs a program: $x" ;;
  esac
done

READONLY_CMDS=" head tail cat grep ls wc echo "
# git subcommands that only read. Every argument that starts with - must match GIT_FLAG exactly:
# an allowlist, so bundled short flags (-nO), abbreviations and new options cannot slip through.
GIT_READ=" log show diff grep status ls-files blame rev-parse merge-base cat-file shortlog describe "
GIT_FLAG='^(--|-[0-9]+|-[nliwvEFIcqzpsuRMt]+|-[ABCU][0-9]+|-L[0-9,+]*|--(oneline|stat|shortstat|numstat|name-only|name-status|patch|no-patch|no-color|cached|staged|all|reverse|graph|decorate|no-merges|merges|first-parent|follow|ignore-case|word-diff|function-context|count|files-with-matches|line-number|full-name|exit-code|quiet|summary|raw|abbrev-commit|porcelain|short|branch|heading|break|type|batch-check|is-inside-work-tree|show-toplevel|abbrev-ref|short=[0-9]+|untracked-files|ignored))$|^--(format|pretty|since|until|after|before|author|committer|grep|diff-filter|max-count|skip|stat|abbrev|date|word-diff|untracked-files|unified|max-depth|relative)=.+$'

check_segment() {
  local seg=$1
  seg="${seg#"${seg%%[![:space:]]*}"}"
  seg="${seg%"${seg##*[![:space:]]}"}"
  [ -n "$seg" ] || return 1
  local -a w; read -r -a w <<< "$seg"
  local first=${w[0]}
  # A function definition (`name ()` or `name()`) runs its body where the name is called. The
  # whitelist already refuses ( and ); this stays as a second wall if the whitelist ever widens.
  local x; for x in "${w[@]:1}"; do case "$x" in *'()') return 1 ;; esac; done
  case "$first" in *'()') return 1 ;; esac

  case "$first" in
    # git reads the config of the repository it finds from the current folder, so a bare
    # repository committed in a reviewed branch could set core.fsmonitor or core.pager and run
    # code. git -C and git -c are refused below; refusing cd closes the last route there.
    cd) return 1 ;;
    git)
      case " $GIT_READ " in *" ${w[1]:-} "*) ;; *) return 1 ;; esac
      # No flag takes the next word as its value, so every word before -- that starts with - is
      # checked. git log's -S and -G take the rest of the word as their text (-SosmSafe); in git
      # grep -G takes none, so there -GOecho is -G -O echo, and -O runs echo on the matches.
      local i
      for ((i = 2; i < ${#w[@]}; i++)); do
        [ "${w[i]}" = "--" ] && break
        case "${w[i]}" in
          -*) printf '%s\n' "${w[i]}" | grep -qE "$GIT_FLAG" && continue
              [ "${w[1]}" = log ] && [[ ${w[i]} =~ ^-[SG].+ ]] || return 1 ;;
        esac
      done
      return 0 ;;
  esac
  case "$READONLY_CMDS" in
    *" $first "*)
      case "$first" in
        tail|head)
          local x; for x in "${w[@]:1}"; do
            case "$x" in --follow*|--retry*|--pid*) return 1 ;; --*) ;; -*[fF]*) return 1 ;; esac
          done ;;
      esac
      return 0 ;;
  esac
  return 1
}

IFS=';' read -r -a segments <<< "$norm"
for seg in "${segments[@]}"; do
  check_segment "$seg" || deny "segment not provably read-only: ${seg# }"
done
allow
