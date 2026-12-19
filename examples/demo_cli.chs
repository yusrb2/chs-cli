# examples/demo_cli.chs - Minimal File Processor CLI Using chs-cli
#
# Run:
#   chant run examples/demo_cli.chs -- --help
#   chant run examples/demo_cli.chs -- build -vv -o out.bin main.chs
#   chant run examples/demo_cli.chs -- --outpt

import "../lib/cli.chs"

task build_demo_spec() -> TEXT:
    f_verb: TEXT = call flag_spec("verbose", "v", FlagKind.Bool, false, "", "", "", "Increase verbosity (-vvv)", true)
    f_out: TEXT = call flag_spec("output", "o", FlagKind.Value, false, "FILE", "a.out", "DEMO_OUT", "Write output to FILE", false)
    f_jobs: TEXT = call flag_spec("jobs", "j", FlagKind.Value, false, "N", "4", "", "Parallel worker count", false)
    p_files: TEXT = call pos_spec("files", false, true, "Input files to process")
    mut b_items: LIST<TEXT> = []
    add [f_out] to [b_items]
    add [f_jobs] to [b_items]
    add [p_files] to [b_items]
    b_al: LIST<TEXT> = ["b"]
    sub_build: TEXT = call cmd_spec("build", "", "Compile input files", [b_al], [b_items])
    mut c_items: LIST<TEXT> = []
    add [p_files] to [c_items]
    c_al: LIST<TEXT> = ["c"]
    sub_check: TEXT = call cmd_spec("check", "", "Validate syntax and purity", [c_al], [c_items])
    mut r_items: LIST<TEXT> = []
    add [f_verb] to [r_items]
    add call subcmd_item([sub_build]) to [r_items]
    add call subcmd_item([sub_check]) to [r_items]
    no_al: LIST<TEXT> = []
    return call cmd_spec("demo", "0.1.0", "Zero-allocation file processor CLI", [no_al], [r_items])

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
        show "Parsed OK"
        return
    if [want_help]:
        call print_help([spec])
        return
    if [want_ver]:
        call print_version([spec])
        return
    bad_s: SLICE = [bad_tok]
    call print_error([spec], CliErr.UnknownFlag, [bad_s])

do run_demo
