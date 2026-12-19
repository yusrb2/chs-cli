# examples/demo_cli.chs - Minimal File Processor CLI Using chs-cli
#
# Run:
#   chant run examples/demo_cli.chs -- --help
#   chant run examples/demo_cli.chs -- build -vv -o out.bin --format=json main.chs
#   chant run examples/demo_cli.chs -- completions fish
#   chant run examples/demo_cli.chs -- --outpt

import "../lib/cli.chs"

task build_demo_spec() -> TEXT:
    f_verb: TEXT = call flag_spec_full("verbose", "v", FlagKind.Bool, false, "", "", "", "Increase verbosity (-vvv)", true, "", "quiet", "", false, false)
    f_quiet: TEXT = call flag_spec_full("quiet", "q", FlagKind.Bool, false, "", "", "", "Suppress output", true, "", "verbose", "", false, false)
    f_color: TEXT = call flag_spec_full("color", "", FlagKind.Bool, false, "", "true", "", "Colorize output", true, "", "", "", true, false)
    f_fmt: TEXT = call flag_spec_full("format", "f", FlagKind.Value, false, "FMT", "text", "", "Output format", false, "json,csv,text", "", "", false, false)
    f_out: TEXT = call flag_spec("output", "o", FlagKind.Value, false, "FILE", "a.out", "DEMO_OUT", "Write output to FILE", false)
    f_jobs: TEXT = call flag_spec("jobs", "j", FlagKind.Value, false, "N", "4", "", "Parallel worker count", false)
    p_files: TEXT = call pos_spec("files", false, true, "Input files to process")
    mut b_items: LIST<TEXT> = []
    add [f_out] to [b_items]
    add [f_jobs] to [b_items]
    add [f_fmt] to [b_items]
    add [p_files] to [b_items]
    b_al: LIST<TEXT> = ["b"]
    sub_build: TEXT = call cmd_spec("build", "", "Compile input files", [b_al], [b_items])
    p_shell: TEXT = call pos_spec("shell", true, false, "Target shell (bash, zsh, fish)")
    mut comp_items: LIST<TEXT> = []
    add [p_shell] to [comp_items]
    no_al: LIST<TEXT> = []
    sub_comp: TEXT = call cmd_spec("completions", "", "Generate shell completions", [no_al], [comp_items])
    mut r_items: LIST<TEXT> = []
    add [f_verb] to [r_items]
    add [f_quiet] to [r_items]
    add [f_color] to [r_items]
    add call subcmd_item([sub_build]) to [r_items]
    add call subcmd_item([sub_comp]) to [r_items]
    return call cmd_spec("demo", "0.1.0", "Zero-allocation file processor CLI", [no_al], [r_items])

task emit_demo_completion(spec: SLICE, sh_arg: TEXT):
    if [sh_arg] == "bash":
        call print_completion([spec], Shell.Bash)
        return
    if [sh_arg] == "zsh":
        call print_completion([spec], Shell.Zsh)
        return
    call print_completion([spec], Shell.Fish)

task run_demo():
    spec_txt: TEXT = call build_demo_spec()
    spec: SLICE = [spec_txt]
    mut argv: LIST<TEXT> = []
    each a in args:
        add [a] to [argv]
    mut bad_tok: ""
    mut want_help: false
    mut want_ver: false
    each a in [argv]:
        if [a] == "--help" or [a] == "-h":
            want_help = true
        if [a] == "--version" or [a] == "-V":
            want_ver = true
        if [bad_tok] is empty and [a] starts with "-":
            bad_tok = [a]
    res: call parse_args([spec], [argv])
    if res.is_ok():
        parsed_txt: TEXT = call parse_args_or([spec], [argv], "")
        parsed: SLICE = [parsed_txt]
        sub: TEXT = call subcommand([parsed])
        if [sub] == "completions":
            call emit_demo_completion([spec], call positional([parsed], 0))
            return
        show "Parsed OK (sub=[sub])"
        return
    if [want_help]:
        _c: NUMBER = call handle_cli_err([spec], CliErr.HelpRequested, "")
        return
    if [want_ver]:
        _c: NUMBER = call handle_cli_err([spec], CliErr.VersionRequested, "")
        return
    bad_s: SLICE = [bad_tok]
    _c: NUMBER = call handle_cli_err([spec], CliErr.UnknownFlag, [bad_s])

do run_demo
