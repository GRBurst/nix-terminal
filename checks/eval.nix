# Eval-level and source-level checks over the kit.
{
  pkgs,
  self,
  tk,
}: let
  inherit (pkgs) lib;
  inherit (tk) mkCheck ownedHome templateHome Co Ct Cf fileHome;

  # --- misc (T6.2, T8.1): fixture -------------------------------------
  # A minimal configuration with the `file` mode source and agent skills
  # left at their default (off). Local on purpose: the nvf branch adds its own `Cf` to lib.nix;
  # the two are deduplicated after the merge.
  fileHomeMisc = tk.mkHome [
    {
      home = {
        username = "tester";
        homeDirectory = "/home/tester";
        stateVersion = "26.05";
      };
      programs.terminalKit = {
        enable = true;
        theme.modeSource = "file";
      };
    }
  ];
  CfMisc = fileHomeMisc.config;
  hasPackage = c: name: lib.any (p: lib.getName p == name) c.home.packages;

  # T8.1: the skill directories every skill is linked into (restated, so a
  # new discovery path is a deliberate edit here too).
  skillDirs = [".agents/skills" ".claude/skills"];
  filesByTarget = c:
    lib.listToAttrs (map (f: {
      name = f.target;
      value = f;
    }) (lib.filter (f: f.enable) (lib.attrValues c.home.file)));
  skillLinks = c: lib.filter (t: lib.any (d: lib.hasPrefix "${d}/" t) skillDirs) (tk.targets c);
  sortStrings = lib.sort (a: b: a < b);
  # Problems with the skill links of configuration `c` (label `l`).
  skillLinkProblems = l: c: let
    names = lib.attrNames c.programs.terminalKit.aiSkills.skills;
    files = filesByTarget c;
    expected = lib.concatMap (d: map (n: "${d}/${n}") names) skillDirs;
    missing = lib.filter (t: !(files ? ${t})) expected;
    extra = lib.subtractLists expected (skillLinks c);
    # P3: nothing under ~/.claude but ~/.claude/skills/<name> links.
    claudeOther = lib.filter (t: lib.hasPrefix ".claude" t && !(lib.hasPrefix ".claude/skills/" t)) (tk.targets c);
    # Neither upstream repository root is a skill directory: a linked root
    # has no SKILL.md at depth 1 (ported from ai-skills-source-nested).
    suffixOf = n:
      if n == "xp-clean-code"
      then "/plugins/xp-clean-code/skills/xp-clean-code"
      else "/skills/${n}";
    notNested =
      lib.filter (
        n: let
          f = files.".agents/skills/${n}" or null;
        in
          f != null && !(lib.hasSuffix (suffixOf n) "${f.source}")
      )
      names;
  in
    lib.optional (names == []) "${l}: no skills configured"
    ++ map (t: "${l}: missing link ${t}") missing
    ++ map (t: "${l}: unexpected link ${t}") extra
    ++ map (t: "${l}: ${t} is under .claude but not a skill link (P3)") claudeOther
    ++ map (n: "${l}: source of ${n} is not the nested upstream skill dir") notNested;

  # T8.1: upstream superpowers skills reviewed and deliberately not linked.
  # Adding a name here is the review record for that exclusion.
  superpowersOptOut = [
    # A meta-skill for debugging the superpowers framework itself.
    "diagnosing-superpowers"
  ];
  # --- end misc fixture ------------------------------------------------

  # --- tmpl --- (T9.1, T9.4)
  # The template flake, evaluated offline: its `outputs` function is called
  # with stub inputs built from this flake's own inputs, with this flake as
  # `nix-terminal` (what `follows` resolves to after `nix flake init`).
  templateDir = "${self}/templates/coder";
  templateFlakePresent = builtins.pathExists "${templateDir}/flake.nix";
  templateFlake = import "${templateDir}/flake.nix";
  templateOutputs = templateFlake.outputs {
    self = templateOutputs // {outPath = templateDir;};
    nix-terminal = self;
    inherit (self.inputs) nixpkgs home-manager;
  };
  templateUser = import "${templateDir}/user.nix";
  # Messages of the failed conditions in `cs` (a list of [cond msg]).
  failures = cs: map (c: builtins.elemAt c 1) (builtins.filter (c: !(builtins.head c)) cs);
  # --- end tmpl ---

  # The rc files a Coder image owns: `sourced` mode writes none of them (P2).
  imageRcFiles = [".zshrc" ".zshenv" ".zprofile" ".bashrc" ".profile" ".bash_profile" ".bash_logout"];

  # --- existing flake ---
  # The README's primary path: the kit added to an existing Home Manager
  # flake, whose own nixpkgs and home-manager the kit follows. Evaluated
  # offline like the template, with this flake as `nix-terminal` and this
  # flake's nixpkgs and home-manager as the consumer's (what `follows`
  # resolves to).
  exampleDir = "${self}/examples/existing-flake";
  exampleFlakePresent = builtins.pathExists "${exampleDir}/flake.nix";
  exampleFlake = import "${exampleDir}/flake.nix";
  exampleOutputs = exampleFlake.outputs {
    self = exampleOutputs // {outPath = exampleDir;};
    nix-terminal = self;
    inherit (self.inputs) nixpkgs home-manager;
  };
  # --- end existing flake ---
in {
  # R2, D11, D12, P15: the kit reads neither `osConfig` nor any Stylix
  # option, so it evaluates the same standalone and inside NixOS.
  # `self` is read-only: every write goes to $TMPDIR.
  no-os-config = pkgs.runCommand "no-os-config" {nativeBuildInputs = [pkgs.ripgrep];} ''
    hits=$TMPDIR/hits
    cd ${self}
    dirs=()
    for d in modules lib packages templates examples; do
      if [ -d "$d" ]; then dirs+=("$d"); fi
    done
    rc=1 # no dirs: nothing to find
    if [ "''${#dirs[@]}" -gt 0 ]; then
      rc=0
      rg --line-number --with-filename --hidden --no-ignore 'osConfig|stylix\.' "''${dirs[@]}" >"$hits" || rc=$?
    fi
    case $rc in
      0) echo "no-os-config: forbidden tokens:" >&2; cat "$hits" >&2; exit 1 ;;
      1) ;;
      *) echo "no-os-config: rg failed ($rc)" >&2; exit 1 ;;
    esac
    touch $out
  '';

  # R2: both test configurations evaluate down to the activation package,
  # with no Stylix module anywhere in the evaluation. The option tree is
  # forced as well: a value is type-checked only when it is read, and a
  # sub-module may not read every option.
  configs-evaluate =
    mkCheck "configs-evaluate"
    (
      builtins.isString Co.home.activationPackage.drvPath
      && builtins.isString Ct.home.activationPackage.drvPath
      && builtins.deepSeq Co.programs.terminalKit true
      && builtins.deepSeq Ct.programs.terminalKit true
      && !(ownedHome.options ? stylix)
      && !(templateHome.options ? stylix)
    )
    "configs-evaluate: a Stylix option is declared in a test configuration";

  # --- port --- (group 4: the content port, `owned` mode)

  # D4, P20. The expected sets are Appendix A's names (A.12), not a list the
  # module exports: the criterion stays independent of the implementation.
  # Cₒ has every package of both sets and devenv's program; Cₜ (dev off) has
  # no package of the dev set, except one that an enabled program of the kit
  # installs itself (direnv is in the dev set and is also `tools.direnv`).
  packages-sets = let
    lib = pkgs.lib;
    general = ["htop" "iotop" "lsof" "wget" "ripgrep" "fd" "tree" "unzip" "zip" "file" "jq"];
    dev = ["clang" "gnumake" "cmakeCurses" "nodejs" "docker-compose" "direnv" "devenv"];
    outs = c: map (p: p.outPath) c.home.packages;
    # The Home Manager programs the kit enables (a literal list: iterating
    # `c.programs` would force removed-option shims, which throw).
    kitPrograms = ["bat" "btop" "lazygit" "fzf" "starship" "zoxide" "direnv" "nix-index" "devenv" "yazi" "git" "zsh" "bash"];
    programPkgs = c:
      map (p: c.programs.${p}.package.outPath)
      (lib.filter (p: c.programs.${p}.enable) kitPrograms);
    missingCo = lib.filter (n: !(lib.elem pkgs.${n}.outPath (outs Co))) (general ++ dev);
    missingCt = lib.filter (n: !(lib.elem pkgs.${n}.outPath (outs Ct))) general;
    offendersCt =
      lib.filter (n: lib.elem pkgs.${n}.outPath (outs Ct) && !(lib.elem pkgs.${n}.outPath (programPkgs Ct))) dev;
  in
    mkCheck "packages-sets"
    (missingCo == [] && missingCt == [] && offendersCt == [] && Co.programs.devenv.enable && !Ct.programs.devenv.enable)
    "packages-sets: missing in Co: ${toString missingCo}; missing in Ct: ${toString missingCt}; dev packages in Ct (P20): ${toString offendersCt}; devenv Co=${lib.boolToString Co.programs.devenv.enable} Ct=${lib.boolToString Ct.programs.devenv.enable}";

  # T4.2. Every tool is on in Cₒ and installs its package. With the tools
  # switched off (and with the kit disabled) none is on — nix-index
  # included, which nix-index-database's module turns on by default.
  tools = let
    lib = pkgs.lib;
    # κ.tools name -> Home Manager program
    hm = {
      bat = "bat";
      btop = "btop";
      lazygit = "lazygit";
      fzf = "fzf";
      starship = "starship";
      zoxide = "zoxide";
      direnv = "direnv";
      nixIndex = "nix-index";
    };
    user.home = {
      username = "tester";
      homeDirectory = "/home/tester";
      stateVersion = "26.05";
    };
    toolsOff =
      (tk.mkHome [
        user
        {
          programs.terminalKit = {
            enable = true;
            tools = lib.mapAttrs (_: _: {enable = false;}) hm;
          };
        }
      ]).config;
    kitOff = (tk.mkHome [user]).config;
    outs = map (p: p.outPath) Co.home.packages;
    notOn = lib.filter (t: !Co.programs.${t}.enable) (lib.attrValues hm);
    noPkg = lib.filter (t: Co.programs.${t}.enable && !(lib.elem Co.programs.${t}.package.outPath outs)) (lib.attrValues hm);
    stillOn = c: lib.filter (t: c.programs.${t}.enable) (lib.attrValues hm);
  in
    mkCheck "tools"
    (notOn == [] && noPkg == [] && stillOn toolsOff == [] && stillOn kitOff == [] && Co.programs.direnv.nix-direnv.enable)
    "tools: off in Co: ${toString notOn}; package missing in Co: ${toString noPkg}; on with tools off: ${toString (stillOn toolsOff)}; on with the kit disabled: ${toString (stillOn kitOff)}; nix-direnv=${lib.boolToString Co.programs.direnv.nix-direnv.enable}";

  # T4.3, R8. Cₒ's yazi flavor files are lib.style's enfocado flavors
  # (expected value derived from `mkYaziFlavor`, compared as parsed TOML),
  # the theme selects them per mode, and κ.yazi.flavorOverrides merges
  # into the one mode it names.
  yazi-flavors = let
    lib = pkgs.lib;
    inherit (self.lib) style;
    withOverride =
      (tk.mkHome [
        {
          home = {
            username = "tester";
            homeDirectory = "/home/tester";
            stateVersion = "26.05";
          };
          programs.terminalKit = {
            enable = true;
            yazi.flavorOverrides.light.mgr.cwd.fg = "#123456";
          };
        }
      ]).config;
    y = Co.programs.yazi;
    evalOk =
      y.enable
      && y.shellWrapperName == "yy"
      && y.enableZshIntegration
      && y.theme.flavor
      == {
        dark = "enfocado-dark";
        light = "enfocado-light";
      };
    compare = v: ''
      toml2json ${y.flavors."enfocado-${v}"}/flavor.toml | jq -S . >got-${v}.json
      toml2json ${pkgs.writeText "want-${v}.toml" (style.mkYaziFlavor style.palettes.enfocado.${v})} | jq -S . >want-${v}.json
      if ! diff -u want-${v}.json got-${v}.json >&2; then
        echo "yazi-flavors: enfocado-${v} differs from mkYaziFlavor palettes.${v} (diff above)" >&2; fail=1
      fi
    '';
    ov = withOverride.programs.yazi.flavors;
  in
    pkgs.runCommand "yazi-flavors" {nativeBuildInputs = [pkgs.remarshal pkgs.jq pkgs.diffutils];} ''
      fail=0
      ${lib.optionalString (!evalOk) ''
        echo "yazi-flavors: Co's programs.yazi (enable, yy wrapper, zsh integration, theme.flavor) is not the kit's" >&2; fail=1
      ''}
      ${lib.concatMapStrings compare ["light" "dark"]}
      [ "$(toml2json ${ov.enfocado-light}/flavor.toml | jq -r .mgr.cwd.fg)" = "#123456" ] \
        || { echo "yazi-flavors: flavorOverrides.light not merged into enfocado-light" >&2; fail=1; }
      [ "$(toml2json ${ov.enfocado-dark}/flavor.toml | jq -r .mgr.cwd.fg)" != "#123456" ] \
        || { echo "yazi-flavors: flavorOverrides.light leaked into enfocado-dark" >&2; fail=1; }
      [ "$fail" = 0 ] || exit 1
      touch $out
    '';

  # T4.4a, D22, P19. Identity-dependent git content is written only with
  # the identity it needs: user.* per value, signing with signingKey,
  # cycle/mylatest with name, resign*/format.signOff with name and email.
  # Cₒ has all of it; Cₜ (no identity) none; a name-only config the
  # name-only part.
  git-identity = let
    lib = pkgs.lib;
    nameOnly =
      (tk.mkHome [
        {
          home = {
            username = "tester";
            homeDirectory = "/home/tester";
            stateVersion = "26.05";
          };
          programs.terminalKit = {
            enable = true;
            git.name = "tester";
          };
        }
      ]).config;
    s = c: c.programs.git.settings;
    aliasNames = c: lib.attrNames ((s c).alias or {});
    nameAliases = ["cycle" "mylatest"];
    fullAliases = ["resign" "resign-om" "resign-head"];
    has = c: names: lib.all (n: lib.elem n (aliasNames c)) names;
    hasNone = c: names: !(lib.any (n: lib.elem n (aliasNames c)) names);
    signOff = c: (s c).format.signOff or null;
    gpg = c: [((s c).commit.gpgsign or null) ((s c).tag.gpgsign or null)];
    problems =
      lib.optional (!Co.programs.git.enable) "git off in Co"
      ++ lib.optional (!(has Co ["st" "lgg" "review"])) "public aliases missing in Co"
      ++ lib.optional ((s Co).user or null
        != {
          name = "tester";
          email = "tester@example.invalid";
          signingkey = "DEADBEEF";
        }) "Co user.* = ${builtins.toJSON ((s Co).user or null)}"
      ++ lib.optional (gpg Co != [true true]) "Co commit/tag.gpgsign = ${builtins.toJSON (gpg Co)}"
      ++ lib.optional (signOff Co != true) "Co format.signOff unset"
      ++ lib.optional (!(has Co (nameAliases ++ fullAliases))) "Co lacks ${toString (nameAliases ++ fullAliases)}"
      ++ lib.optional ((s Ct) ? user) "Ct user.* = ${builtins.toJSON (s Ct).user}"
      ++ lib.optional (gpg Ct != [null null]) "Ct commit/tag.gpgsign = ${builtins.toJSON (gpg Ct)}"
      ++ lib.optional (signOff Ct != null) "Ct format.signOff set"
      ++ lib.optional (!(hasNone Ct (nameAliases ++ fullAliases))) "Ct has an identity alias"
      ++ lib.optional ((s nameOnly).user or null != {name = "tester";}) "name-only user.* = ${builtins.toJSON ((s nameOnly).user or null)}"
      ++ lib.optional (!(has nameOnly nameAliases) || !(hasNone nameOnly fullAliases)) "name-only: wrong identity aliases"
      ++ lib.optional (signOff nameOnly != null) "name-only format.signOff set";
  in
    mkCheck "git-identity" (problems == []) "git-identity: ${lib.concatStringsSep "; " problems}";

  # T4.4b, R16 `par`. `clus` clones from κ.git.githubUser's fork: present
  # in Cₒ (githubUser = "tester", body otherwise the original's), absent
  # in Cₜ (githubUser = null).
  git-clus = let
    lib = pkgs.lib;
    want = "!f() { IN=(\${1//// }); git clone git@github.com:tester/\${IN[1]} && cd \${IN[1]} && git remote add upstream git@github.com:$1 && git remote -v ; }; f";
    got = c: c.programs.git.settings.alias.clus or null;
  in
    mkCheck "git-clus" (got Co == want && got Ct == null)
    "git-clus: Co clus = ${builtins.toJSON (got Co)} (want ${builtins.toJSON want}); Ct clus = ${builtins.toJSON (got Ct)} (want null)";

  # T4.4b, P18 for git. κ.git.extraAliases merge into the aliases,
  # κ.git.includes reach programs.git.includes, and κ.git.tigExtraConfig
  # is appended to the kit's tig/config (Cₒ, without it, gets the file
  # unchanged).
  git-hooks = let
    lib = pkgs.lib;
    tigExtra = "bind generic Z !true\n";
    include = {
      condition = "gitdir:~/work/";
      path = "~/work/.gitconfig";
    };
    hooked =
      (tk.mkHome [
        {
          home = {
            username = "tester";
            homeDirectory = "/home/tester";
            stateVersion = "26.05";
          };
          programs.terminalKit = {
            enable = true;
            git.includes = [include];
            git.tigExtraConfig = tigExtra;
          };
        }
      ]).config;
    base = builtins.readFile "${self}/modules/terminal-kit/git/tig/config";
    tig = c: c.xdg.configFile."tig/config".text;
    problems =
      lib.optional ((Co.programs.git.settings.alias.tk-probe or null) != "status") "Co alias tk-probe missing"
      ++ lib.optional (!(lib.any (i: i.condition == include.condition && i.path == include.path) hooked.programs.git.includes)) "includes not passed to programs.git.includes"
      ++ lib.optional (tig Co != base) "Co tig/config is not the kit's file"
      ++ lib.optional (tig hooked != tig Ct + tigExtra) "tigExtraConfig not appended to tig/config";
  in
    mkCheck "git-hooks" (problems == []) "git-hooks: ${lib.concatStringsSep "; " problems}";

  # tig signing binds follow git.signingKey (user report: `C` in tig failed
  # on the workspace with "gpg failed to sign"). With a key (Cₒ) the kit's
  # tig/config is byte-identical to the file, so a keyed host keeps its
  # bindings; without one (Cₜ) exactly the signing binds differ: commits
  # keep the sign-off (`-s`) without `-S`, and `tag -s` becomes `tag -a`.
  # `stash push -S` is `--staged`, not signing, and stays.
  git-tig-signing = let
    lib = pkgs.lib;
    base = builtins.readFile "${self}/modules/terminal-kit/git/tig/config";
    tigLines = c: lib.splitString "\n" c.xdg.configFile."tig/config".text;
    baseLines = lib.splitString "\n" base;
    changed = c: lib.filter (l: !(lib.elem l baseLines)) (tigLines c);
    wantChanged = [
      "bind main    T !git tag -a"
      "bind status  C !git commit -s"
      "bind status  A !git commit -s --amend"
      "bind stage   A !git commit -s --amend"
      "bind stage   C !git commit -s"
    ];
    signingBinds = c: lib.filter (l: lib.hasPrefix "bind " l && (lib.hasInfix "git commit -S" l || lib.hasInfix "git tag -s" l)) (tigLines c);
    problems =
      lib.optional (Co.xdg.configFile."tig/config".text != base) "Co (signingKey set): tig/config differs from the kit's file"
      ++ lib.optional (signingBinds Ct != []) "Ct (no signingKey): signing binds remain: ${builtins.toJSON (signingBinds Ct)}"
      ++ lib.optional (changed Ct != wantChanged) "Ct: changed lines ${builtins.toJSON (changed Ct)}, want ${builtins.toJSON wantChanged}"
      ++ lib.optional (!(lib.elem "bind stage   P !git stash push -S" (tigLines Ct))) "Ct: stash push -S (staged) was changed";
  in
    mkCheck "git-tig-signing" (problems == []) ("git-tig-signing:\n" + lib.concatStringsSep "\n" problems);

  # T4.5. The public session variables of A.2 are set (with their values)
  # in Cₒ and Cₜ; none of the desktop ones is.
  env = let
    lib = pkgs.lib;
    public = {
      EDITOR = "nvim";
      SUDO_EDITOR = "nvim";
      VISUAL = "nvim";
      SBT_OPTS = "-Xms1G -Xmx4G -Xss16M";
      AUTOSSH_GATETIME = "0";
    };
    desktop = ["BROWSER" "_JAVA_AWT_WM_NONREPARENTING" "AWT_TOOLKIT" "QT_QPA_PLATFORMTHEME" "XCURSOR_SIZE" "NIXOS_OZONE_WL"];
    wrong = c: lib.filter (n: (c.home.sessionVariables.${n} or null) != public.${n}) (lib.attrNames public);
    desk = c: lib.filter (n: c.home.sessionVariables ? ${n}) desktop;
  in
    mkCheck "env" (wrong Co == [] && wrong Ct == [] && desk Co == [] && desk Ct == [])
    "env: missing or different in Co: ${toString (wrong Co)}; in Ct: ${toString (wrong Ct)}; desktop variables in Co: ${toString (desk Co)}; in Ct: ${toString (desk Ct)}";

  # T4.6a, P18, F2, R15. zsh is on with the kit's aliases (a sample of
  # A.1's public rows, the A.15 Q1/Q2 ones included) and κ.zsh.extraAliases
  # merged in; history goes to κ.zsh.historyPath; dotDir is explicit;
  # zsh-system-clipboard is loaded only with clipboard = "system" (Cₒ),
  # not with "osc52" (Cₜ).
  zsh-hooks = let
    lib = pkgs.lib;
    z = c: c.programs.zsh;
    # T4.6b: initContent. A sample of A.1's public functions and settings;
    # HISTFILE is set once (Home Manager's history.path line, not a
    # second literal); κ.zsh.extraInit comes after the kit's content.
    probeInit = "tk_probe_init() { :; }";
    withInit =
      (tk.mkHome [
        {
          home = {
            username = "tester";
            homeDirectory = "/home/tester";
            stateVersion = "26.05";
          };
          programs.terminalKit = {
            enable = true;
            zsh.extraInit = probeInit;
          };
        }
      ]).config;
    lastPublic = "function ollama_update() {";
    initLines = c: map lib.trim (lib.splitString "\n" (z c).initContent);
    initSample = ["function precmd {" "export KEYTIMEOUT=1" "cdg() {" "fif() {" "drclean?() {" "search_replace() {" lastPublic];
    initMissing = c: lib.filter (l: !(lib.elem l (initLines c))) initSample;
    histfile = c: lib.filter (lib.hasPrefix "HISTFILE=") (initLines c);
    indexOf = l: c: lib.lists.findFirstIndex (x: x == l) null (initLines c);
    initAfter = let
      i = indexOf probeInit withInit;
      j = indexOf lastPublic withInit;
    in
      i != null && j != null && i > j;
    sample = ["rm" "ls" "cdp" "t" "nd" "ssh" "rcp" "v" "g" "dr" "drps" "has_dns" "won" "serve" "nload"];
    missing = c: lib.filter (a: !((z c).shellAliases ? ${a})) sample;
    plugins = c: map (p: p.name) (z c).plugins;
    problems =
      lib.optional (!(z Co).enable || !(z Ct).enable) "zsh off"
      ++ lib.optional (missing Co != []) "Co lacks aliases ${toString (missing Co)}"
      ++ lib.optional (missing Ct != []) "Ct lacks aliases ${toString (missing Ct)}"
      ++ lib.optional (((z Co).shellAliases.tk-probe or null) != "true") "Co: κ.zsh.extraAliases.tk-probe not merged"
      ++ lib.optional ((z Co).shellGlobalAliases.H or null != "| head") "Co: global alias H missing"
      ++ lib.optional ((z Co).history.path != Co.programs.terminalKit.zsh.historyPath) "Co history.path = ${(z Co).history.path}"
      ++ lib.optional ((z Ct).history.path != Ct.programs.terminalKit.zsh.historyPath) "Ct history.path = ${(z Ct).history.path}"
      ++ lib.optional ((z Co).dotDir != "${Co.xdg.configHome}/zsh") "Co dotDir = ${toString (z Co).dotDir}"
      ++ lib.optional (!(lib.elem "zsh-system-clipboard" (plugins Co))) "Co (system clipboard) lacks zsh-system-clipboard"
      ++ lib.optional (lib.elem "zsh-system-clipboard" (plugins Ct)) "Ct (osc52) loads zsh-system-clipboard"
      ++ lib.optional (!(lib.all (p: lib.elem p (plugins Ct)) ["zsh-print-alias" "mill-zsh-completions"])) "Ct lacks a public plugin"
      ++ lib.optional (initMissing Co != []) "Co initContent lacks: ${lib.concatStringsSep " | " (initMissing Co)}"
      ++ lib.optional (lib.length (histfile Co) != 1) "Co HISTFILE lines: ${builtins.toJSON (histfile Co)}"
      ++ lib.optional (!initAfter) "κ.zsh.extraInit is not after the kit's initContent";
  in
    mkCheck "zsh-hooks" (problems == []) "zsh-hooks: ${lib.concatStringsSep "; " problems}";

  # κ.zsh.commandBell: precmd no longer rings after every command; one
  # guarded BEL line in the add-zsh-hook functions, with the threshold and
  # the ignore list from the options; minSeconds = null leaves no bell code.
  zsh-command-bell = let
    init = b:
      (tk.mkHome [
        {
          home = {
            username = "tester";
            homeDirectory = "/home/tester";
            stateVersion = "26.05";
          };
          programs.terminalKit = {
            enable = true;
            zsh.commandBell = b;
          };
        }
      ]).config.programs.zsh.initContent;
    ls = t: map lib.trim (lib.splitString "\n" t);
    bels = t: lib.length (lib.filter (lib.hasInfix "\\007") (ls t));
    d = Co.programs.zsh.initContent;
    off = init {minSeconds = null;};
    every = init {
      minSeconds = 0;
      ignore = ["foo"];
    };
    problems =
      lib.optional (lib.elem ''echo -en "\007" # after every command, set the window to urgent, by ringing the bell'' (ls d)) "Co: precmd still rings"
      ++ lib.optional (bels d != 1) "Co: ${toString (bels d)} BEL lines, want 1"
      ++ lib.optional (!lib.all (s: lib.hasInfix s d) [">= 180 ))" "_tk_bell_ignore=(nvim " " claude " " watch v vb fiv fivl)" "add-zsh-hook preexec _tk_bell_preexec" "add-zsh-hook precmd _tk_bell_precmd"]) "Co: default hook incomplete"
      ++ lib.optional (bels off != 0 || lib.hasInfix "_tk_bell" off) "minSeconds = null: bell code present"
      ++ lib.optional (!(lib.hasInfix ">= 0 ))" every && lib.hasInfix "_tk_bell_ignore=(${lib.escapeShellArgs ["foo"]})" every)) "0/[foo] not applied";
  in
    mkCheck "zsh-command-bell" (problems == []) "zsh-command-bell: ${lib.concatStringsSep "; " problems}";

  # T4.7, F17, R5. Terminal-only output in Cₒ's initContent (cursor-shape
  # and title escapes, the bell, tput) runs only with a terminal on
  # stdout: every such line lies inside an `if [[ -t 1 ]]; then … fi`
  # block, or follows `[[ -t 1 ]] || return` in its function. Line-based
  # scan (splitString, hasInfix), no regex.
  zsh-tty-guard = let
    lib = pkgs.lib;
    patterns = ["echo -ne '\\e[" "echo -ne \"\\e[" "printf '\\e[" "(tput " "/bin/tput " "\\007" "\\e]0;" "\\033]0;"];
    isOutput = t: lib.any (p: lib.hasInfix p t) patterns;
    isIf = t: lib.hasPrefix "if " t && lib.hasSuffix "then" t;
    step = s: line: let
      t = lib.trim line;
      bad = isOutput t && s.guard == 0 && !s.fn;
    in {
      guard =
        if s.guard > 0
        then
          (
            if isIf t
            then s.guard + 1
            else if t == "fi"
            then s.guard - 1
            else s.guard
          )
        else if t == "if [[ -t 1 ]]; then"
        then 1
        else 0;
      fn =
        if t == "[[ -t 1 ]] || return"
        then true
        else if t == "}"
        then false
        else s.fn;
      bad = s.bad ++ lib.optional bad t;
    };
    result = lib.foldl' step {
      guard = 0;
      fn = false;
      bad = [];
    } (lib.splitString "\n" Co.programs.zsh.initContent);
    # The scan must see the lines it guards: at least the start-up cursor
    # escape and the LESS_TERMCAP tput calls.
    seen = lib.filter isOutput (lib.splitString "\n" Co.programs.zsh.initContent);
  in
    mkCheck "zsh-tty-guard" (result.bad == [] && lib.length seen >= 14)
    "zsh-tty-guard: unguarded terminal output: ${lib.concatStringsSep " | " result.bad} (lines matched: ${toString (lib.length seen)})";

  # T4.8, P18 for bash. bash is on in Cₒ and Cₜ, and κ.bash.extraAliases
  # reach programs.bash.shellAliases.
  bash-aliases = let
    lib = pkgs.lib;
    b = c: c.programs.bash;
  in
    mkCheck "bash-aliases"
    ((b Co).enable && (b Ct).enable && ((b Co).shellAliases.tk-probe or null) == "true")
    "bash-aliases: bash Co=${lib.boolToString (b Co).enable} Ct=${lib.boolToString (b Ct).enable}; Co tk-probe = ${builtins.toJSON ((b Co).shellAliases.tk-probe or null)} (want \"true\")";
  # --- end port ---

  # --- tmpl --- (T9.1, T9.4)

  # S1 proxy, R17. Cₜ carries R17's settings and the user file has exactly
  # R17's edits. The checked-in template targets x86_64-linux, so compare its
  # activation derivation with Cₜ only when this check uses that same system.
  template-evaluates = let
    kit = Ct.programs.terminalKit;
    hc = templateOutputs.homeConfigurations.${templateUser.name} or null;
    isTemplateSystem = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
    problems = failures [
      [(builtins.attrNames templateUser == ["homeDirectory" "name" "stateVersion"]) "user.nix has fields ${toString (builtins.attrNames templateUser)}; R17 allows exactly homeDirectory name stateVersion"]
      [(Ct.home.username == "coder" && Ct.home.homeDirectory == "/home/coder") "user defaults are ${Ct.home.username} ${Ct.home.homeDirectory}, expected coder /home/coder"]
      [(Ct.home.stateVersion == templateUser.stateVersion) "home.stateVersion is not user.nix's"]
      [Ct.programs.home-manager.enable "programs.home-manager.enable is off"]
      [kit.enable "the kit is disabled"]
      [(kit.shellIntegration == "sourced") "shellIntegration = ${kit.shellIntegration}"]
      [(kit.clipboard == "osc52") "clipboard = ${kit.clipboard}"]
      [(kit.theme.modeSource == "terminal") "theme.modeSource = ${kit.theme.modeSource}"]
      [kit.aiSkills.enable "aiSkills.enable is off"]
      [(!kit.packages.dev.enable) "packages.dev.enable is on"]
      [(kit.git.name == null && kit.git.email == null && kit.git.signingKey == null) "a git identity is set (D22)"]
      [templateFlakePresent "templates/coder/flake.nix does not exist"]
      [(templateFlakePresent && hc != null) "the template flake has no homeConfigurations.${templateUser.name}"]
      [(!isTemplateSystem || (templateFlakePresent && hc != null && hc.activationPackage.drvPath == Ct.home.activationPackage.drvPath)) "the template flake's homeConfigurations.${templateUser.name} is not Ct"]
    ];
  in
    mkCheck "template-evaluates" (problems == []) "template-evaluates: ${pkgs.lib.concatStringsSep "; " problems}";

  # S2 proxy, R17. The template pins the home-manager CLI through
  # nix-terminal's inputs and exposes it as a package, next to the home
  # configuration named after user.nix.
  template-exposes-hm-cli = let
    lib = pkgs.lib;
    ins = templateFlake.inputs or {};
    hmCli = ["packages" "x86_64-linux" "home-manager"];
    problems = failures [
      [templateFlakePresent "templates/coder/flake.nix does not exist"]
      [(templateFlakePresent && (ins.nix-terminal.url or null) == "github:GRBurst/nix-terminal") "inputs.nix-terminal.url is not github:GRBurst/nix-terminal"]
      [(templateFlakePresent && (ins.nixpkgs.follows or null) == "nix-terminal/nixpkgs") "inputs.nixpkgs does not follow nix-terminal/nixpkgs"]
      [(templateFlakePresent && (ins.home-manager.follows or null) == "nix-terminal/home-manager") "inputs.home-manager does not follow nix-terminal/home-manager"]
      [(templateFlakePresent && lib.hasAttrByPath hmCli templateOutputs) "packages.x86_64-linux.home-manager is missing"]
      [(templateFlakePresent && lib.hasAttrByPath hmCli templateOutputs && (lib.getAttrFromPath hmCli templateOutputs).outPath == self.inputs.home-manager.packages.x86_64-linux.home-manager.outPath) "packages.x86_64-linux.home-manager is not the pinned home-manager CLI"]
      [(templateFlakePresent && builtins.attrNames (templateOutputs.homeConfigurations or {}) == [templateUser.name]) "homeConfigurations is not exactly [${templateUser.name}]"]
    ];
  in
    mkCheck "template-exposes-hm-cli" (problems == []) "template-exposes-hm-cli: ${lib.concatStringsSep "; " problems}";

  # R1. The flake exports exactly R1's output groups (what `nix flake show`
  # lists), each with R1's members, and the root has the MIT LICENSE (D20).
  outputs-shape = let
    lib = pkgs.lib;
    o = self.outputs;
    names = s: builtins.attrNames (o.${s} or {});
    groups = ["checks" "formatter" "homeModules" "lib" "packages" "templates"];
    systems = ["aarch64-linux" "x86_64-linux"];
    themes = ["alacritty-theme-enfocado-dark" "alacritty-theme-enfocado-light"];
    expectedPackageNames = themes ++ ["default"];
    systemProblems = lib.concatMap (system: let
      pkgsOut = o.packages.${system} or {};
      packageNames = builtins.attrNames pkgsOut;
      themeNames = lib.intersectLists themes packageNames;
      notMit = lib.filter (name: (pkgsOut.${name}.meta.license.spdxId or null) != "MIT") themeNames;
      formatter = o.formatter.${system} or null;
      expectedFormatter = self.inputs.nixpkgs.legacyPackages.${system}.alejandra;
    in
      failures [
        [(packageNames == expectedPackageNames) "packages.${system}: ${toString packageNames}, expected ${toString expectedPackageNames}"]
        [(notMit == []) "packages.${system} without MIT licence metadata: ${toString notMit}"]
        [(formatter != null && (formatter.outPath or null) == expectedFormatter.outPath) "formatter.${system} is not Alejandra from nixpkgs.${system}"]
      ])
    systems;
    licence = builtins.readFile "${self}/LICENSE";
    problems =
      failures [
        [(builtins.attrNames o == groups) "output groups are ${toString (builtins.attrNames o)}, expected ${toString groups}"]
        [(names "homeModules" == ["default"]) "homeModules: ${toString (names "homeModules")}, expected default"]
        [(names "lib" == ["style"]) "lib: ${toString (names "lib")}, expected style"]
        [(names "templates" == ["coder"]) "templates: ${toString (names "templates")}, expected coder"]
        [(names "packages" == systems) "packages systems: ${toString (names "packages")}, expected ${toString systems}"]
        [(names "checks" == systems) "checks systems: ${toString (names "checks")}, expected ${toString systems}"]
        [(names "formatter" == systems) "formatter systems: ${toString (names "formatter")}, expected ${toString systems}"]
        [(lib.hasPrefix "MIT License\n" licence && lib.hasInfix "Copyright (c) 2026 GRBurst\n" licence) "LICENSE is not the MIT licence of D20"]
      ]
      ++ systemProblems;
  in
    mkCheck "outputs-shape" (problems == []) "outputs-shape: ${lib.concatStringsSep "; " problems}";

  # R1, §6. Every workflow passes actionlint (with shellcheck for `run:`),
  # and one runs `nix flake check --keep-going` on every push.
  ci-workflow-lint =
    pkgs.runCommand "ci-workflow-lint" {
      nativeBuildInputs = [pkgs.actionlint pkgs.shellcheck pkgs.yq-go pkgs.jq];
    } ''
      cd ${self}
      wf=.github/workflows/check.yml
      if [ ! -f "$wf" ]; then
        echo "ci-workflow-lint: $wf does not exist" >&2
        exit 1
      fi
      actionlint -no-color .github/workflows/*.yml >&2 || {
        echo "ci-workflow-lint: actionlint failed" >&2
        exit 1
      }
      # `on` as a string, a list or a map; push without branch filters.
      push=$(yq -o json '.on' "$wf" | jq 'if type == "string" then [.] elif type == "array" then . else to_entries | map(select(.value == null) | .key) end | index("push") != null')
      if [ "$push" != true ]; then
        echo "ci-workflow-lint: $wf does not run on every push" >&2
        exit 1
      fi
      runs=$(yq '[.jobs[].steps[].run | select(. != null) | select(test("nix flake check --keep-going"))] | length' "$wf")
      if [ "$runs" -lt 1 ]; then
        echo "ci-workflow-lint: no step of $wf runs 'nix flake check --keep-going'" >&2
        exit 1
      fi
      touch $out
    '';
  # --- end tmpl ---

  # --- existing flake ---
  # The README's "Add to an existing Home Manager flake" path composes: the
  # example's home configuration evaluates with the kit next to a user's own
  # config; the packages both install (ripgrep, jq) are one store path each;
  # the user's `programs.fzf.enable` merges with the kit's; `sourced` mode
  # writes no image rc file; and the kit follows the user's nixpkgs and
  # home-manager. A second import of nvf's module is an evaluation error.
  existing-flake-example = let
    lib = pkgs.lib;
    ins = exampleFlake.inputs or {};
    hcs = exampleOutputs.homeConfigurations or {};
    hc = hcs.tester or null;
    c = hc.config;
    ok = exampleFlakePresent && hc != null;
    overlapping = ["ripgrep" "jq"];
    named = n: lib.filter (p: lib.getName p == n) c.home.packages;
    distinctOuts = n: lib.unique (map (p: p.outPath) (named n));
    notOnce = lib.filter (n: lib.length (distinctOuts n) != 1) overlapping;
    notOverlapping = lib.filter (n: lib.length (named n) < 2) overlapping;
    rcWritten = lib.filter (t: lib.elem t imageRcFiles) (tk.targets c);
    problems =
      failures [
        [exampleFlakePresent "examples/existing-flake/flake.nix does not exist"]
        [(exampleFlakePresent && (ins.nix-terminal.url or null) == "github:GRBurst/nix-terminal") "inputs.nix-terminal.url is not github:GRBurst/nix-terminal"]
        [(exampleFlakePresent && (ins.nix-terminal.inputs.nixpkgs.follows or null) == "nixpkgs") "inputs.nix-terminal.inputs.nixpkgs does not follow nixpkgs"]
        [(exampleFlakePresent && (ins.nix-terminal.inputs.home-manager.follows or null) == "home-manager") "inputs.nix-terminal.inputs.home-manager does not follow home-manager"]
        [(exampleFlakePresent && (ins.home-manager.inputs.nixpkgs.follows or null) == "nixpkgs") "inputs.home-manager.inputs.nixpkgs does not follow nixpkgs"]
        [(exampleFlakePresent && builtins.attrNames hcs == ["tester"]) "homeConfigurations is not exactly [tester]"]
      ]
      # Only with a configuration to read: the messages below force it.
      ++ lib.optionals ok (failures [
        [(builtins.isString c.home.activationPackage.drvPath) "the activation package does not evaluate"]
        [c.programs.terminalKit.enable "programs.terminalKit.enable is off"]
        [(c.programs.terminalKit.shellIntegration == "sourced") "shellIntegration is not sourced"]
        [(notOverlapping == []) "not installed by both the user and the kit: ${toString notOverlapping}"]
        [(notOnce == []) "overlapping packages with more than one store path: ${toString notOnce}"]
        [c.programs.fzf.enable "programs.fzf.enable is off"]
        [(rcWritten == []) "sourced mode writes image rc files: ${toString rcWritten}"]
      ]);
  in
    mkCheck "existing-flake-example" (problems == []) "existing-flake-example: ${lib.concatStringsSep "; " problems}";
  # --- end existing flake ---

  # D23, PD12: the kit's 79 keymaps (the private flake's 80 minus the private
  # `<leader>vv`) come first, and `nvf.extraKeymaps` follow them.
  nvf-extra-keymaps = let
    maps = Co.programs.nvf.settings.vim.keymaps;
    extra = Co.programs.terminalKit.nvf.extraKeymaps;
    view = k: {inherit (k) mode key action desc;};
    kitCount = lib.length maps - lib.length extra;
    keys = map (k: k.key) maps;
  in
    mkCheck "nvf-extra-keymaps"
    (
      Co.programs.nvf.enable
      && extra != []
      && kitCount == 79
      && map view (lib.drop kitCount maps) == map view extra
      && !(lib.elem "<leader>vv" keys)
    )
    "nvf-extra-keymaps: want 79 kit keymaps (no <leader>vv), then ${builtins.toJSON (map view extra)}; got keys ${builtins.toJSON keys}";

  # D23, F18: in `file` mode the generated Lua carries the private flake's
  # theme hook verbatim at the head of its `custom-functions` section, and
  # vim-enfocado is built exactly as there. The expected values are copied
  # from the private flake's features/nvf.nix (the consuming flake cannot be
  # read from here). With `theme.enable = false` neither is shipped.
  nvf-file-mode = let
    vim = c: c.programs.nvf.settings.vim;
    linesOf = c: lib.splitString "\n" (vim c).builtLuaConfigRC;
    # every index at which `block` occurs in `lines` (linear in `lines`)
    occurrences = block: lines: let
      n = lib.length block;
      starts = lib.filter (i: lib.elemAt lines i == lib.head block) (lib.range 0 (lib.length lines - n));
    in
      lib.filter (i: lib.sublist i n lines == block) starts;
    hook = lib.splitString "\n" ''
      -- SECTION: custom-functions
      -- Follow the shared darkman mode state without rebuilding Neovim.
      local function apply_enfocado_mode()
        local state_home = vim.env.XDG_STATE_HOME or (vim.env.HOME .. "/.local/state")
        local mode_file = state_home .. "/my-theme/mode"
        local ok, lines = pcall(vim.fn.readfile, mode_file)
        local mode = ok and lines[1] or "light"

        if mode ~= "dark" then
          mode = "light"
        end

        vim.o.background = mode
        vim.g.enfocado_style = "nature"
        pcall(vim.cmd.colorscheme, "enfocado")
      end

      apply_enfocado_mode()
      vim.api.nvim_create_autocmd("Signal", {
        pattern = "SIGUSR1",
        callback = apply_enfocado_mode,
      })

      -- Smart Home: toggle between col 0 and first non-blank'';
    pin = {
      pname = "vim-enfocado";
      version = "unstable-2026-04-29";
      rev = "2a8fffdff1a20473f0fbacef10f2fb356e039b31";
      outputHash = "1ircbl87rxn2l7frywg8xr88y63vqkjp0zfk5j5fc5cryvzrzvmk";
    };
    pluginOf = c: let
      p = (vim c).extraPlugins.vim-enfocado.package or null;
    in
      if p == null
      then null
      else {
        inherit (p) pname version;
        inherit (p.src) rev outputHash;
      };
    neon =
      (fileHome.extendModules {
        modules = [{programs.terminalKit.theme.nvf.enfocadoStyle = "neon";}];
      }).config;
    off =
      (fileHome.extendModules {
        modules = [{programs.terminalKit.theme.enable = false;}];
      }).config;
    L = linesOf Cf;
    offText = (vim off).builtLuaConfigRC;
  in
    mkCheck "nvf-file-mode"
    (
      lib.length (occurrences hook L)
      == 1
      && pluginOf Cf == pin
      && lib.filter (l: lib.hasInfix "enfocado_style" l) (linesOf neon) == ["  vim.g.enfocado_style = \"neon\""]
      && pluginOf off == null
      && !(lib.hasInfix "apply_enfocado_mode" offText)
      && !(lib.hasInfix "/my-theme/mode" offText)
    )
    (lib.concatStringsSep "\n" [
      "nvf-file-mode:"
      "  hook occurrences: ${toString (lib.length (occurrences hook L))} (want 1)"
      "  hook lines missing: ${builtins.toJSON (lib.filter (l: !(lib.elem l L)) hook)}"
      "  plugin: ${builtins.toJSON (pluginOf Cf)} (want ${builtins.toJSON pin})"
      "  enfocadoStyle = \"neon\": ${builtins.toJSON (lib.filter (l: lib.hasInfix "enfocado_style" l) (linesOf neon))}"
      "  theme.enable = false: plugin ${builtins.toJSON (pluginOf off)}, hook ${lib.boolToString (lib.hasInfix "apply_enfocado_mode" offText)}, state file ${lib.boolToString (lib.hasInfix "/my-theme/mode" offText)}"
    ]);

  # S9 proxy, F14: the Nix language server is `nil`.
  nvf-nix-lsp = let
    servers = Co.programs.nvf.settings.vim.languages.nix.lsp.servers;
  in
    mkCheck "nvf-nix-lsp"
    (servers == ["nil"])
    "nvf-nix-lsp: languages.nix.lsp.servers = ${builtins.toJSON servers}, want [\"nil\"]";

  # --- misc (T6.2, T8.1) ---------------------------------------------

  # R9: the mode override command exists only with the `terminal` mode
  # source; with `file`, darkman and my-style-switch own the state file.
  mode-command-installed =
    mkCheck "mode-command-installed"
    (hasPackage Ct "nix-terminal-mode"
      && hasPackage Co "nix-terminal-mode"
      && !(hasPackage CfMisc "nix-terminal-mode"))
    "mode-command-installed: nix-terminal-mode must be in Ct and Co (terminal) and absent from CfMisc (file); got Ct=${lib.boolToString (hasPackage Ct "nix-terminal-mode")} Co=${lib.boolToString (hasPackage Co "nix-terminal-mode")} CfMisc=${lib.boolToString (hasPackage CfMisc "nix-terminal-mode")}";

  # S16, P3, D13: every configured skill is linked into both skill
  # directories and nothing else is; nothing else lands under ~/.claude;
  # sources are the nested upstream skill dirs; with aiSkills off (the
  # default) there is no link at all.
  ai-skills-links = let
    problems =
      skillLinkProblems "Ct" Ct
      ++ skillLinkProblems "Co" Co
      ++ map (t: "CfMisc (aiSkills off): unexpected link ${t}") (skillLinks CfMisc)
      ++ map (t: "CfMisc (aiSkills off): unexpected ${t}")
      (lib.filter (lib.hasPrefix ".claude") (tk.targets CfMisc));
  in
    mkCheck "ai-skills-links" (problems == [])
    ("ai-skills-links:\n" + lib.concatStringsSep "\n" problems);

  # Every configured skill exists in its upstream input, and no upstream
  # superpowers skill is left unreviewed (ported from the consuming flake's
  # ai-skills-upstream-inventory). The linked set is read from the
  # configuration; the upstream set from the pinned input:
  #   (a) configured \ upstream              = {}
  #   (b) upstream \ (configured u optOut)   = {}
  ai-skills-inventory = let
    skills = Ct.programs.terminalKit.aiSkills.skills;
    spRoot = "${self.inputs.superpowers}/skills";
    upstream =
      sortStrings (lib.attrNames
        (lib.filterAttrs (_: t: t == "directory") (builtins.readDir spRoot)));
    configuredSp = lib.filter (n: "${skills.${n}}" == "${spRoot}/${n}") (lib.attrNames skills);
    absent = lib.filter (n: !(builtins.pathExists "${skills.${n}}/SKILL.md")) (lib.attrNames skills);
    unreviewed = lib.subtractLists (configuredSp ++ superpowersOptOut) upstream;
    problems =
      lib.optional (skills == {}) "no skills configured"
      ++ map (n: "configured but absent upstream: ${n}") absent
      ++ map (n: "unreviewed upstream superpowers skill: ${n} (link it in ai-skills.nix or add it to superpowersOptOut in checks/eval.nix)") unreviewed;
  in
    mkCheck "ai-skills-inventory" (problems == [])
    ("ai-skills-inventory:\n" + lib.concatStringsSep "\n" problems);

  # --- end misc --------------------------------------------------------

  # --- sourced --- (group 5, T7.3: `sourced` shell integration)

  # T5.1, P2, R5, S7 proxy. In `sourced` mode (Cₜ) Home Manager writes no
  # image rc file; the two entry files, the redirected bashrc and
  # <dotDir>/.zshrc exist. Cₒ (`owned`) keeps its rc files.
  sourced-no-rc-files = let
    rc = imageRcFiles;
    entries = [
      ".config/terminal-kit/init.zsh"
      ".config/terminal-kit/init.bash"
      ".config/terminal-kit/bash/bashrc"
      ".config/terminal-kit/zsh/.zshrc"
    ];
    owned = [".zshenv" ".bashrc" ".profile" ".bash_profile"];
    present = c: lib.filter (t: lib.elem t (tk.targets c));
    problems =
      lib.optional (present Ct rc != []) "Ct writes image rc files: ${toString (present Ct rc)}"
      ++ lib.optional (present Ct entries != entries) "Ct lacks entry files: ${toString (lib.subtractLists (present Ct entries) entries)}"
      ++ lib.optional (present Co owned != owned) "Co (owned) lacks rc files: ${toString (lib.subtractLists (present Co owned) owned)}";
  in
    mkCheck "sourced-no-rc-files" (problems == []) "sourced-no-rc-files: ${lib.concatStringsSep "; " problems}";

  # T5.3, P11, F2, R5 (S5 proxy). Cₜ's zsh history file is under $HOME
  # and resolved at evaluation time (no shell variable in the path).
  history-path = let
    p = Ct.programs.zsh.history.path;
  in
    mkCheck "history-path"
    (lib.hasPrefix "${Ct.home.homeDirectory}/" p && !(lib.hasInfix "$" p))
    "history-path: Ct history.path = ${p}, want an eval-time path under ${Ct.home.homeDirectory}/";

  # T7.3, R15. zsh-system-clipboard is not loaded with clipboard = "osc52"
  # (Cₜ), and still is with "system" (Cₒ); the OSC 52 widget is in
  # Cₜ's zsh init and not in Cₒ's.
  zsh-osc52-plugins = let
    plugins = c: map (p: p.name) c.programs.zsh.plugins;
    widget = c: lib.hasInfix "_tk_osc52()" c.programs.zsh.initContent;
    problems =
      lib.optional (lib.elem "zsh-system-clipboard" (plugins Ct)) "Ct (osc52) loads zsh-system-clipboard"
      ++ lib.optional (!(lib.elem "zsh-system-clipboard" (plugins Co))) "Co (system) lacks zsh-system-clipboard"
      ++ lib.optional (!(widget Ct)) "Ct (osc52) lacks the OSC 52 widget"
      ++ lib.optional (widget Co) "Co (system) has the OSC 52 widget";
  in
    mkCheck "zsh-osc52-plugins" (problems == []) "zsh-osc52-plugins: ${lib.concatStringsSep "; " problems}";

  # Review follow-up (bdocs #5): an entry file sources nix.sh through an
  # unquoted `$HOME`, so bash splits a home directory containing spaces.
  # Every `. ` (source) statement in both entry files quotes its argument.
  entry-files-quoted = let
    entryTexts = map (t: {
      inherit t;
      text = (lib.findFirst (f: f.enable && f.target == t) null (lib.attrValues Ct.home.file)).text or "";
    }) [".config/terminal-kit/init.zsh" ".config/terminal-kit/init.bash"];
    # a source statement: `. <arg>` at line start or after `then`/`;`
    unquoted = e:
      lib.filter (l: let
        parts = lib.splitString ". " l;
      in
        lib.any (p: lib.hasPrefix "$" p || lib.hasPrefix "/" p) (lib.drop 1 parts)
        && (lib.hasInfix "then . " l || lib.hasPrefix ". " (lib.trim l)))
      (lib.splitString "\n" e.text);
    problems = lib.concatMap (e:
      lib.optional (e.text == "") "${e.t}: no text"
      ++ map (l: "${e.t}: unquoted source argument: ${lib.trim l}") (unquoted e))
    entryTexts;
  in
    mkCheck "entry-files-quoted" (problems == []) ("entry-files-quoted:\n" + lib.concatStringsSep "\n" problems);

  # --- end sourced ---

  # --- nvim2 (T7.1) ----------------------------------------------------

  # R15, D19, S27 proxy: with `clipboard = "osc52"` (Ct) Neovim copies
  # through the OSC 52 provider and never sends a read query; no X11 or
  # Wayland clipboard tool is installed. `system` (Co) keeps the tools.
  clipboard-osc52-eval = let
    vim = c: c.programs.nvf.settings.vim;
    lua = c: (vim c).builtLuaConfigRC;
    tools = ["xclip" "wl-clipboard" "xsel"];
    toolsOf = c: lib.filter (n: lib.elem n tools) (map lib.getName (vim c).extraPackages);
    problems =
      lib.optional (!(lib.hasInfix "vim.ui.clipboard.osc52" (lua Ct))) "Ct: Lua lacks vim.ui.clipboard.osc52"
      ++ lib.optional (lib.hasInfix ".paste(" (lua Ct)) "Ct: Lua contains a .paste( call (an OSC 52 read query)"
      ++ map (n: "Ct: nvf extraPackages contain ${n}") (toolsOf Ct)
      ++ lib.optional ((vim Ct).clipboard.registers != "unnamedplus") "Ct: clipboard.registers = ${builtins.toJSON (vim Ct).clipboard.registers}, want unnamedplus"
      ++ lib.optional (toolsOf Co != ["wl-clipboard" "xclip"]) "Co: nvf clipboard tools ${builtins.toJSON (toolsOf Co)}, want [wl-clipboard, xclip]"
      ++ lib.optional ((vim Co).clipboard.registers != "unnamedplus") "Co: clipboard.registers = ${builtins.toJSON (vim Co).clipboard.registers}, want unnamedplus"
      ++ lib.optional (lib.hasInfix "vim.ui.clipboard.osc52" (lua Co)) "Co (system): Lua contains vim.ui.clipboard.osc52";
  in
    mkCheck "clipboard-osc52-eval" (problems == [])
    ("clipboard-osc52-eval:\n" + lib.concatStringsSep "\n" problems);

  # --- end nvim2 -------------------------------------------------------

  # --- final --- (T9.2, T9.3, T5.7)

  # R6, P3–P5, S8 proxy. The template configuration leaves Claude Code
  # alone: no session variable ANTHROPIC_*/CLAUDE_*/AWS_* (P4), no package,
  # binary, alias or shell function named claude (P5), nothing under
  # ~/.claude but ~/.claude/skills/<name> (P3), and the dev set off. The
  # generated shell texts (every file under ~/.config/terminal-kit/, and
  # hm-session-vars.sh) are scanned line by line at build time, so an
  # `alias claude=`, a `claude()` function or an `export CLAUDE_…` in
  # initContent is caught too.
  claude-noninterference = let
    claudeNames = ["claude" "claude-code"];
    forbiddenVar = n: lib.any (p: lib.hasPrefix p n) ["ANTHROPIC_" "CLAUDE_" "AWS_"];
    varSets = {
      "home.sessionVariables" = Ct.home.sessionVariables;
      "programs.zsh.sessionVariables" = Ct.programs.zsh.sessionVariables;
      "programs.bash.sessionVariables" = Ct.programs.bash.sessionVariables;
      "systemd.user.sessionVariables" = Ct.systemd.user.sessionVariables;
    };
    aliasSets = {
      "home.shellAliases" = Ct.home.shellAliases;
      "programs.zsh.shellAliases" = Ct.programs.zsh.shellAliases;
      "programs.zsh.shellGlobalAliases" = Ct.programs.zsh.shellGlobalAliases;
      "programs.bash.shellAliases" = Ct.programs.bash.shellAliases;
    };
    badVars = lib.concatLists (lib.mapAttrsToList (s: vs: map (n: "${s}.${n}") (lib.filter forbiddenVar (lib.attrNames vs))) varSets);
    badAliases = lib.concatLists (lib.mapAttrsToList (s: as: lib.optional (as ? claude) "${s}.claude") aliasSets);
    badPkgs = lib.filter (p: lib.elem (p.meta.mainProgram or null) claudeNames || lib.elem (lib.getName p) claudeNames) Ct.home.packages;
    claudeOther = lib.filter (t: lib.hasPrefix ".claude" t && !(lib.hasPrefix ".claude/skills/" t)) (tk.targets Ct);
    problems =
      map (v: "session variable ${v} (P4)") badVars
      ++ map (a: "alias ${a} (P5)") badAliases
      ++ map (p: "package ${lib.getName p} provides claude (P5)") badPkgs
      ++ map (t: "${t} is under .claude but not a skill link (P3)") claudeOther
      ++ lib.optional Ct.programs.terminalKit.packages.dev.enable "the dev package set is on";
    # The generated shell texts: the entry files, <dotDir>/.zsh*, the
    # redirected bashrc (all under .config/terminal-kit/), and the session
    # variables script.
    texts =
      map (f: {
        name = f.target;
        path = "${f.source}";
      }) (lib.filter (f: f.enable && lib.hasPrefix ".config/terminal-kit/" f.target) (lib.attrValues Ct.home.file))
      ++ [
        {
          name = "hm-session-vars.sh";
          path = "${Ct.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh";
        }
      ];
    mustScan = [".config/terminal-kit/init.zsh" ".config/terminal-kit/init.bash" ".config/terminal-kit/zsh/.zshrc" ".config/terminal-kit/bash/bashrc"];
    unscanned = lib.subtractLists (map (t: t.name) texts) mustScan;
    # POSIX ERE for grep -E (build time, not builtins.match).
    fnRe = ''(^|[;&|({[:space:]])(function[[:space:]]+claude([[:space:](){]|$)|claude[[:space:]]*\(\))'';
    aliasRe = ''(^|[;&|[:space:]])alias[[:space:]]+(-[a-zA-Z-]*[[:space:]]+)*['"]?claude['"]?='';
    exportRe = ''(^|[;&|[:space:]])(export|declare[[:space:]]+-x|typeset[[:space:]]+-x)[[:space:]]+(ANTHROPIC_|CLAUDE_|AWS_)[A-Za-z0-9_]*='';
  in
    pkgs.runCommand "claude-noninterference" {nativeBuildInputs = [pkgs.gnugrep];} ''
      fail=0
      ${lib.concatMapStrings (p: ''
          echo ${lib.escapeShellArg "claude-noninterference: ${p}"} >&2; fail=1
        '')
        (problems ++ map (t: "${t} is not among the scanned texts") unscanned)}
      for n in ${toString claudeNames}; do
        if [ -e ${Ct.home.path}/bin/$n ]; then
          echo "claude-noninterference: the profile has bin/$n (P5)" >&2; fail=1
        fi
      done
      scan() { # label file-or-directory (the zsh plugins are directories)
        local hits rc
        for re in ${lib.escapeShellArg fnRe} ${lib.escapeShellArg aliasRe} ${lib.escapeShellArg exportRe}; do
          rc=0; hits=$(grep -rnE "$re" "$2") || rc=$?
          case $rc in
            0) printf 'claude-noninterference: %s: %s\n' "$1" "$hits" >&2; fail=1 ;;
            1) ;;
            *) echo "claude-noninterference: grep failed on $1 ($rc)" >&2; fail=1 ;;
          esac
        done
      }
      ${lib.concatMapStrings (t: ''
          scan ${lib.escapeShellArg t.name} ${t.path}
        '')
        texts}
      [ "$fail" = 0 ] || exit 1
      touch $out
    '';

  # T5.7, R5. The kit's zsh start-up runs no external command the kit does
  # not install: every `tput` in Co's and Ct's initContent is ncurses' by
  # store path, and so is precmd's `grep` (it runs before every prompt,
  # the first included). A command word is bare when it starts the text or
  # follows one of `( ;|&` or whitespace or a backquote; `output ` is not
  # `tput `.
  zsh-tput-pinned = let
    seps = ["(" " " ";" "|" "&" "\t" "\n" "`"];
    # occurrences of the command word `cmd` in `text`: {bare, pinned}
    uses = cmd: dir: text: let
      chunks = lib.splitString "${cmd} " text;
      befores = lib.take (lib.length chunks - 1) chunks;
      isBare = b: b == "" || lib.any (s: lib.hasSuffix s b) seps;
      isPinned = b: lib.hasSuffix "${dir}/bin/" b;
    in {
      bare = lib.length (lib.filter isBare befores);
      pinned = lib.length (lib.filter isPinned befores);
    };
    tputDir = lib.getBin pkgs.ncurses;
    grepDir = lib.getBin pkgs.gnugrep;
    init = c: c.programs.zsh.initContent;
    # the body of `function precmd {` up to its closing `}` line
    precmd = c: let
      ls = lib.splitString "\n" (init c);
      start = lib.lists.findFirstIndex (l: lib.trim l == "function precmd {") (lib.length ls) ls;
      from = lib.drop (start + 1) ls;
      end = lib.lists.findFirstIndex (l: lib.trim l == "}") (lib.length from) from;
    in
      lib.concatStringsSep "\n" (lib.take end from);
    problems = l: c: let
      t = uses "tput" "${tputDir}" (init c);
      g = uses "grep" "${grepDir}" (precmd c);
    in
      lib.optional (t.bare != 0) "${l}: ${toString t.bare} bare tput in initContent"
      ++ lib.optional (t.pinned < 13) "${l}: ${toString t.pinned} tput by ${tputDir}/bin/, want at least 13 (LESS_TERMCAP)"
      ++ lib.optional (g.bare != 0 || g.pinned != 1) "${l}: precmd has ${toString g.bare} bare grep and ${toString g.pinned} by ${grepDir}/bin/, want 0 and 1";
    all = problems "Co" Co ++ problems "Ct" Ct;
  in
    mkCheck "zsh-tput-pinned" (all == []) "zsh-tput-pinned: ${lib.concatStringsSep "; " all}";
  # --- end final ---
}
