# S3, S4 (Snippet 6): interactive shells started through the entry files,
# in a fake $HOME built from the template configuration's Home Manager
# outputs (PD6).
#
# Home Manager's generated files embed eval-time absolute paths (HISTFILE,
# the zsh plugin directory, the entry files' targets). The fake $HOME
# must therefore be the configuration's home directory: `CtS` is Cₜ with
# `home.homeDirectory = "/build/home"` (a user.nix edit R17 allows), and
# the check refuses to run unless the sandbox build directory is /build
# (Nix's default `sandbox-build-dir`).
{
  pkgs,
  lib,
  templateHome,
}: let
  fakeHome = "/build/home";
  CtS =
    (templateHome.extendModules {
      modules = [{home.homeDirectory = lib.mkForce fakeHome;}];
    }).config;
  # S3: the literal list is the criterion.
  tools = ["starship" "fzf" "zoxide" "direnv" "nix-locate" "yazi" "bat" "btop" "lazygit" "git" "nvim"];
  # P17: derived.
  aliases = lib.attrNames CtS.programs.zsh.shellAliases;
  entryDir = ".config/terminal-kit";
  snippet = sh: ''if [ -r "$HOME/${entryDir}/init.${sh}" ]; then . "$HOME/${entryDir}/init.${sh}"; fi'';
  # A check running `body` in the fake $HOME: the image's rc files are
  # reduced to the one-time snippets.
  inFakeHome = name: body:
    pkgs.runCommand name {
      nativeBuildInputs = [pkgs.zsh pkgs.bashInteractive pkgs.coreutils pkgs.gnugrep pkgs.gawk pkgs.util-linux];
    } ''
      set -euo pipefail
      if [ "$NIX_BUILD_TOP" != /build ]; then
        echo "${name}: needs the sandbox build directory /build (got $NIX_BUILD_TOP)" >&2
        exit 1
      fi
      fail() { printf '${name}: %s\n' "$*" >&2; exit 1; }
      mkhome() {
        mkdir -p "$1"
        cp -rs --no-preserve=mode ${CtS.home-files}/. "$1"/
        ln -s ${CtS.home.path} "$1/.nix-profile"
        printf '%s\n' ${lib.escapeShellArg (snippet "zsh")} >"$1/.zshrc"
        printf '%s\n' ${lib.escapeShellArg (snippet "bash")} >"$1/.bashrc"
      }
      export HOME=${fakeHome} USER=${CtS.home.username}
      unset TERM ZDOTDIR
      mkhome "$HOME"
      cd "$HOME"

      ${body}
      touch $out
    '';
in {
  sourced-shell-smoke = inFakeHome "sourced-shell-smoke" ''

    zsh -n "$HOME/${entryDir}/init.zsh" || fail "zsh -n init.zsh"
    zsh -n "$HOME/${entryDir}/zsh/.zshrc" || fail "zsh -n <dotDir>/.zshrc"
    bash -n "$HOME/${entryDir}/init.bash" || fail "bash -n init.bash"
    bash -n "$HOME/${entryDir}/bash/bashrc" || fail "bash -n bashrc"

    # case silent (S4, P13)
    rc=0; zsh -ilc true >"$TMPDIR/out" 2>"$TMPDIR/err" || rc=$?
    if [ "$rc" -ne 0 ] || [ -s "$TMPDIR/out" ] || [ -s "$TMPDIR/err" ]; then
      echo "silent: zsh -ilc true: exit $rc; stdout, stderr:" >&2
      cat -v "$TMPDIR/out" "$TMPDIR/err" >&2
      exit 1
    fi

    # case tty (T5.7, R5): with a terminal on stdout (a pty from
    # `script`) and no tput on PATH, the terminal-only start-up output
    # runs without an error, and LESS_TERMCAP_* are set by the kit's tput.
    if command -v tput >/dev/null; then fail "tty: tput is on the builder's PATH"; fi
    rc=0; TERM=xterm-256color script -qec 'zsh -ic "print -r -- LEN=\''${#LESS_TERMCAP_md}"' "$TMPDIR/tty.log" \
      </dev/null >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 0 ] || grep -qa -e 'not found' -e 'tput' "$TMPDIR/tty.log" || ! grep -qa 'LEN=[1-9]' "$TMPDIR/tty.log"; then
      echo "tty: exit $rc; the terminal's output:" >&2; cat -v "$TMPDIR/tty.log" >&2; exit 1
    fi

    # case resolve (S3, P17)
    for t in ${lib.escapeShellArgs tools}; do
      zsh -ic "type $t" >/dev/null 2>&1 || fail "resolve: $t"
    done
    for a in ${lib.escapeShellArgs aliases}; do
      zsh -ic "alias -- $a" >/dev/null 2>&1 || fail "resolve alias: $a"
    done
    [ -z "$(zsh -ic 'print -r -- ''${ZDOTDIR-}' 2>/dev/null)" ] || fail "resolve: ZDOTDIR is set"

    # case history (S5 proxy, P11): the history file's directory is
    # created under $HOME; the shell reports that path as HISTFILE.
    histfile=$(zsh -ic 'print hi >/dev/null; print -r -- $HISTFILE' 2>/dev/null)
    [ "$histfile" = ${lib.escapeShellArg CtS.programs.zsh.history.path} ] || fail "history: HISTFILE = $histfile"
    case $histfile in "$HOME"/*) ;; *) fail "history: $histfile is not under $HOME" ;; esac
    [ -d "$(dirname "$histfile")" ] || fail "history: $(dirname "$histfile") does not exist"

    # case nested (S6, P12, P13), zsh and bash: a child interactive shell
    # started from a parent one repeats no PATH entry more often than the
    # parent has it, and writes nothing to stderr. The loaded guard is not
    # exported, so the child runs its rc files again (`rerun`: a kit alias
    # in zsh, a Home Manager bash shopt in bash; neither is inherited).
    for sh in zsh bash; do
      case $sh in
        zsh) rerun='alias g' ;;
        bash) rerun='shopt -q globstar' ;;
      esac
      if $sh -ic 'env' 2>/dev/null | grep -q '^__tk_'; then fail "nested $sh: a loaded guard is exported"; fi
      parent=$($sh -ic 'printf %s "$PATH"' 2>/dev/null)
      $sh -ic "$sh -i -c '$rerun >/dev/null || printf NOT-RERUN; printf %s \"\$PATH\"' >$TMPDIR/child 2>$TMPDIR/childerr" 2>/dev/null
      if grep -q NOT-RERUN "$TMPDIR/child"; then fail "nested $sh: the child did not run the entry file ($rerun)"; fi
      # Without a controlling terminal, `bash -i` itself (also with
      # --norc) prints its two job-control lines; they are not the kit's.
      grep -v -e '^bash: cannot set terminal process group (' -e '^bash: no job control in this shell$' \
        "$TMPDIR/childerr" >"$TMPDIR/childerr.kit" || true
      if [ -s "$TMPDIR/childerr.kit" ]; then
        echo "nested $sh: child stderr:" >&2; cat -v "$TMPDIR/childerr.kit" >&2; exit 1
      fi
      tr : '\n' <"$TMPDIR/child" | sort | uniq -c >"$TMPDIR/cc"
      printf %s "$parent" | tr : '\n' | sort | uniq -c >"$TMPDIR/pc"
      while read -r n e; do
        p=$(awk -v e="$e" '$2 == e { print $1 }' "$TMPDIR/pc")
        [ "$n" -le "''${p:-0}" ] || fail "nested $sh: PATH entry $e appears $n times in the child, ''${p:-0} in the parent"
      done <"$TMPDIR/cc"
    done

    # case dangling (S15, K7, PD13): the store is absent, so the entry
    # symlinks dangle; the guarded snippet skips them without a word.
    export HOME=/build/d
    mkdir -p "$HOME/${entryDir}"
    for sh in zsh bash; do
      ln -s /nix/store/00000000000000000000000000000000-absent/init.$sh "$HOME/${entryDir}/init.$sh"
      cp "${fakeHome}/.''${sh}rc" "$HOME/.''${sh}rc"
      rc=0; $sh -ic true >"$TMPDIR/out" 2>"$TMPDIR/err" || rc=$?
      grep -v -e '^bash: cannot set terminal process group (' -e '^bash: no job control in this shell$' \
        "$TMPDIR/err" >"$TMPDIR/err.kit" || true
      if [ "$rc" -ne 0 ] || [ -s "$TMPDIR/out" ] || [ -s "$TMPDIR/err.kit" ]; then
        echo "dangling $sh: exit $rc; stdout, stderr:" >&2
        cat -v "$TMPDIR/out" "$TMPDIR/err.kit" >&2
        exit 1
      fi
    done
  '';

  # T7.3, PD8, R15 (S29 proxy). In Cₜ (osc52) zsh's vi yank widgets send
  # the cut buffer to the terminal clipboard: `_tk_osc52` writes
  # OSC 52 with a one-line base64 payload to $TERMINAL_KIT_OSC52_TTY.
  zsh-osc52-encode = inFakeHome "zsh-osc52-encode" ''
    export TERMINAL_KIT_OSC52_TTY=$TMPDIR/tty
    # stdout goes to /dev/null: the builder's own stdout may be a terminal,
    # which would run the terminal-only start-up output.

    # short input: byte for byte
    zsh -ic '_tk_osc52 abc' >/dev/null 2>"$TMPDIR/err" || fail "short: exit $? ($(cat "$TMPDIR/err"))"
    printf '\e]52;c;YWJj\a' >"$TMPDIR/want"
    cmp -s "$TMPDIR/tty" "$TMPDIR/want" || fail "short: got $(cat -v "$TMPDIR/tty"), want $(cat -v "$TMPDIR/want")"

    # 200 bytes: base64 longer than one line (76), the payload has no newline
    long=$(head -c 200 /dev/zero | tr '\0' x)
    rm -f "$TMPDIR/tty"
    zsh -ic "_tk_osc52 $long" >/dev/null 2>"$TMPDIR/err" || fail "long: exit $? ($(cat "$TMPDIR/err"))"
    printf '\e]52;c;%s\a' "$(printf %s "$long" | base64 -w 0)" >"$TMPDIR/want"
    cmp -s "$TMPDIR/tty" "$TMPDIR/want" || fail "long: got $(cat -v "$TMPDIR/tty"), want $(cat -v "$TMPDIR/want")"
    [ "$(tr -cd '\n' <"$TMPDIR/tty" | wc -c)" -eq 0 ] || fail "long: newline in the payload"

    # the three vi yank widgets are the kit's
    for w in vi-yank vi-yank-eol vi-yank-whole-line; do
      got=$(zsh -ic "zmodload zsh/zleparameter; print -r -- \''${widgets[$w]}" 2>/dev/null)
      [ "$got" = "user:_tk-$w" ] || fail "widget $w is '$got', want 'user:_tk-$w'"
    done
  '';

  # κ.zsh.commandBell (Cₜ default: 180 s). On a pty (`script`), the
  # hook functions ring once after a long command, not after a short or
  # ignored one (typed or alias-expanded first word), not on Ctrl-C/^Z,
  # not without a preexec, and not without a terminal on stdout. Under
  # `zsh -ic` the title precmd/preexec never run, so every BEL is the
  # bell's. No `script -e`: hook return codes other than 0 are expected.
  zsh-command-bell-pty = inFakeHome "zsh-command-bell-pty" ''
    bels() {
      printf '%s\n' "$1" >"$TMPDIR/case.zsh"
      script -qc "zsh -ic 'source $TMPDIR/case.zsh'" /dev/null </dev/null 2>/dev/null | tr -cd '\a' | wc -c
    }
    expect() { got=$(bels "$2"); [ "$got" -eq "$1" ] || fail "$1 BEL wanted, got $got: $2"; }
    long='_tk_bell_start=$((EPOCHSECONDS - 180))'
    expect 0 ':' # baseline: start-up rings nothing
    expect 1 "_tk_bell_preexec make; $long; _tk_bell_precmd"
    expect 0 '_tk_bell_preexec make; _tk_bell_start=$((EPOCHSECONDS - 120)); _tk_bell_precmd'
    expect 1 "_tk_bell_preexec make; $long; _tk_bell_precmd; _tk_bell_precmd" # reset: once
    expect 0 '_tk_bell_precmd' # shell start, empty Enter
    expect 0 "_tk_bell_preexec 'nvim x'; $long; _tk_bell_precmd"
    expect 0 "_tk_bell_preexec 'sudo FOO=1 /usr/bin/vim x'; $long; _tk_bell_precmd"
    expect 1 "_tk_bell_preexec 'sudo make'; $long; _tk_bell_precmd"
    expect 0 "_tk_bell_preexec 'e x' 'nvim x' 'nvim x'; $long; _tk_bell_precmd" # alias-expanded
    expect 0 "_tk_bell_preexec make; $long; (exit 130); _tk_bell_precmd" # Ctrl-C
    expect 0 "_tk_bell_preexec make; $long; (exit 148); _tk_bell_precmd" # ^Z
    expect 1 "_tk_bell_preexec make; $long; (exit 1); _tk_bell_precmd"
    expect 0 "_tk_bell_preexec make; $long; _tk_bell_precmd | cat" # no tty on stdout
  '';
}
