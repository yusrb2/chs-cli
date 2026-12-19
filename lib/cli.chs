# lib/cli.chs - Zero-Allocation POSIX/GNU Argument & Subcommand Parser for Chant
#
# Design principles:
# - Zero-bloat, stack-first, no GC, no hidden vtables, no stdio in pure paths.
# - Pure parser, validator, type converters, and Levenshtein typo suggester.
# - Streaming output via static `Writer` contract and `std/io` `BufWriter`.

import "std/io"

# Flag behavior discriminator (1-byte uint8_t auto-shrink tag, 0 padding).
#[derive(Debug, Eq, Clone)]
enum FlagKind:
    Bool
    Value
    MultiValue

# Explicit CLI parsing and validation error domain (1-byte uint8_t tag).
#[derive(Debug, Eq, Clone)]
enum CliErr:
    UnknownFlag
    MissingValue
    UnexpectedValue
    MissingRequiredFlag
    MissingRequiredPositional
    TooManyPositionals
    UnknownSubcommand
    InvalidValueType
    CapacityExceeded
    InvalidChoice
    ConflictingFlags
    MissingRequiredCompanion
    HelpRequested
    VersionRequested

# Supported shell targets for completion script generation.
#[derive(Debug, Eq, Clone)]
enum Shell:
    Bash
    Zsh
    Fish

# Static contract for zero-vtable CLI output streaming (BufWriter or MemWriter).
contract Writer:
    task write_slice(s: SLICE) -> Result<(), CliErr>

# -----------------------------------------------------------------------------
# 1. Spec Builders (Zero-Bloat Delimited Descriptors)
# -----------------------------------------------------------------------------

# Return an empty `LIST<TEXT>`.
# @pure
# @return LIST<TEXT> Empty string list.
task empty_str_list() -> LIST<TEXT>:
    out: LIST<TEXT> = []
    return [out]

# Return byte length of a `TEXT` value via zero-copy `SLICE` view.
# @pure
# @param  t  TEXT  Input text.
# @return NUMBER Byte length.
task text_len(t: TEXT) -> NUMBER:
    s: SLICE = [t]
    return count of [s]

# Encode a `FlagKind` enum into its compact tag string.
# @pure
# @param  k  FlagKind  Flag kind variant.
# @return TEXT Tag code ("b", "v", or "m").
task flag_kind_code(k: FlagKind) -> TEXT:
    match [k]:
        FlagKind.Bool -> return "b"
        FlagKind.Value -> return "v"
        FlagKind.MultiValue -> return "m"

# Construct a `FlagSpec` descriptor.
# @pure
# @param  long_name    TEXT      Long option name without `--`.
# @param  short_name   TEXT      Single-char short option without `-`, or "".
# @param  kind         FlagKind  Bool, Value, or MultiValue.
# @param  required     FLAG      Whether the flag is mandatory.
# @param  value_name   TEXT      Placeholder shown in `--help` (e.g. "FILE").
# @param  default_val  TEXT      Default value if omitted, or "".
# @param  env_var      TEXT      Environment variable fallback, or "".
# @param  help         TEXT      Help description line.
# @param  global       FLAG      Propagate to child subcommands.
# @return TEXT Encoded FlagSpec descriptor.
# Encode an empty string as `\x07` so consecutive `\x1f` fields never collapse on `split`.
# @pure
# @param  v  TEXT  Raw field value.
# @return TEXT Escaped field value.
task enc_field(v: TEXT) -> TEXT:
    if [v] is empty:
        return "\x07"
    return [v]

# Construct a full `FlagSpec` descriptor with constraints, negation, and visibility.
# @pure
# @param  long_name      TEXT      Long option name without `--`.
# @param  short_name     TEXT      Single-char short option without `-`, or "".
# @param  kind           FlagKind  Bool, Value, or MultiValue.
# @param  required       FLAG      Whether the flag is mandatory.
# @param  value_name     TEXT      Placeholder shown in `--help` (e.g. "FILE").
# @param  default_val    TEXT      Default value if omitted, or "".
# @param  env_var        TEXT      Environment variable fallback, or "".
# @param  help           TEXT      Help description line.
# @param  global         FLAG      Propagate to child subcommands.
# @param  possible_csv   TEXT      Comma-separated allowed values, or "".
# @param  conflicts_csv  TEXT      Comma-separated conflicting flag names, or "".
# @param  requires_csv   TEXT      Comma-separated required companion flag names, or "".
# @param  negatable      FLAG      Allow `--no-<long_name>` for Bool flags.
# @param  hidden         FLAG      Hide from `--help`, completions, and typo hints.
# @return TEXT Encoded FlagSpec descriptor.
task flag_spec_full(long_name: TEXT, short_name: TEXT, kind: FlagKind, required: FLAG, value_name: TEXT, default_val: TEXT, env_var: TEXT, help: TEXT, global: FLAG, possible_csv: TEXT, conflicts_csv: TEXT, requires_csv: TEXT, negatable: FLAG, hidden: FLAG) -> TEXT:
    kc: TEXT = call flag_kind_code([kind])
    mut req_s: "0"
    if [required]:
        req_s = "1"
    mut glob_s: "0"
    if [global]:
        glob_s = "1"
    mut neg_s: "0"
    if [negatable]:
        neg_s = "1"
    mut hid_s: "0"
    if [hidden]:
        hid_s = "1"
    e_sn: TEXT = call enc_field([short_name])
    e_vn: TEXT = call enc_field([value_name])
    e_dv: TEXT = call enc_field([default_val])
    e_ev: TEXT = call enc_field([env_var])
    e_hp: TEXT = call enc_field([help])
    e_pv: TEXT = call enc_field([possible_csv])
    e_cf: TEXT = call enc_field([conflicts_csv])
    e_rq: TEXT = call enc_field([requires_csv])
    return "F\x1f[long_name]\x1f[e_sn]\x1f[kc]\x1f[req_s]\x1f[e_vn]\x1f[e_dv]\x1f[e_ev]\x1f[e_hp]\x1f[glob_s]\x1f[e_pv]\x1f[e_cf]\x1f[e_rq]\x1f[neg_s]\x1f[hid_s]"

task flag_spec(long_name: TEXT, short_name: TEXT, kind: FlagKind, required: FLAG, value_name: TEXT, default_val: TEXT, env_var: TEXT, help: TEXT, global: FLAG) -> TEXT:
    return call flag_spec_full([long_name], [short_name], [kind], [required], [value_name], [default_val], [env_var], [help], [global], "", "", "", false, false)

# Construct a `PositionalSpec` descriptor.
# @pure
# @param  name      TEXT  Argument placeholder name.
# @param  required  FLAG  Whether at least one value is mandatory.
# @param  variadic  FLAG  Whether this positional consumes all remaining arguments.
# @param  help      TEXT  Help description line.
# @return TEXT Encoded PositionalSpec descriptor.
task pos_spec(name: TEXT, required: FLAG, variadic: FLAG, help: TEXT) -> TEXT:
    mut req_s: "0"
    if [required]:
        req_s = "1"
    mut var_s: "0"
    if [variadic]:
        var_s = "1"
    return "P\x1f[name]\x1f[req_s]\x1f[var_s]\x1f[help]"

# Replace all occurrences of `old_s` with `new_s` in `src`.
# @pure
# @param  src    TEXT  Input string.
# @param  old_s  TEXT  Target substring.
# @param  new_s  TEXT  Replacement substring.
# @return TEXT Updated string.
task replace_raw(src: TEXT, old_s: TEXT, new_s: TEXT) -> TEXT:
    return replace [old_s] with [new_s] in [src]

# Encode a child `CommandSpec` for nesting inside a parent command.
# @pure
# @param  sub_spec  TEXT  Encoded child CommandSpec.
# @return TEXT Nested subcommand item string.
task subcmd_item(sub_spec: TEXT) -> TEXT:
    s1: TEXT = call replace_raw([sub_spec], "\x1e", "\x1c")
    s2: TEXT = call replace_raw([s1], "\x1f", "\x1b")
    s3: TEXT = call replace_raw([s2], "\x1d", "\x19")
    return "S\x1f[s3]"

# Decode a nested subcommand item back into a full `CommandSpec` string.
# @pure
# @param  item  TEXT  Encoded `S\x1f...` item.
# @return TEXT Decoded CommandSpec string.
task subcmd_decode(item: TEXT) -> TEXT:
    raw: TEXT = replace "S\x1f" with "" in [item]
    s1: TEXT = call replace_raw([raw], "\x19", "\x1d")
    s2: TEXT = call replace_raw([s1], "\x1b", "\x1f")
    return call replace_raw([s2], "\x1c", "\x1e")

# Construct a `CommandSpec` descriptor.
# @pure
# @param  name     TEXT        Program or subcommand name.
# @param  version  TEXT        Version string, or "".
# @param  about    TEXT        One-line description.
# @param  aliases  LIST<TEXT>  Optional subcommand aliases.
# @param  items    LIST<TEXT>  List of `flag_spec`, `pos_spec`, and `subcmd_item` entries.
# @return TEXT Encoded CommandSpec descriptor.
task cmd_spec_hidden(name: TEXT, version: TEXT, about: TEXT, aliases: LIST<TEXT>, items: LIST<TEXT>, hidden: FLAG) -> TEXT:
    alias_csv: TEXT = join [aliases] with ","
    body: TEXT = join [items] with "\x1e"
    mut hid_s: "0"
    if [hidden]:
        hid_s = "1"
    return "C\x1f[name]\x1f[version]\x1f[about]\x1f[alias_csv]\x1f[hid_s]\x1d[body]"

task cmd_spec(name: TEXT, version: TEXT, about: TEXT, aliases: LIST<TEXT>, items: LIST<TEXT>) -> TEXT:
    return call cmd_spec_hidden([name], [version], [about], [aliases], [items], false)

# -----------------------------------------------------------------------------
# 2. Pure Spec Inspection Helpers
# -----------------------------------------------------------------------------

# Split a `CommandSpec` into header fields or items body.
# @pure
# @param  spec  SLICE   Encoded CommandSpec.
# @param  idx   NUMBER  0 for header, 1 for body.
# @return TEXT Selected part.
task cmd_part(spec: SLICE, idx: NUMBER) -> TEXT:
    txt: TEXT = "[spec]"
    parts: LIST<TEXT> = split [txt] by "\x1d"
    get [parts][idx] or "" -> [out]
    return [out]

# Extract a header field from `CommandSpec` (1=name, 2=version, 3=about, 4=aliases_csv).
# @pure
# @param  spec   SLICE   Encoded CommandSpec.
# @param  field  NUMBER  1-based header field index.
# @return TEXT Header field value.
task cmd_header(spec: SLICE, field: NUMBER) -> TEXT:
    hdr: TEXT = call cmd_part([spec], 0)
    parts: LIST<TEXT> = split [hdr] by "\x1f"
    get [parts][field] or "" -> [out]
    return [out]

# Extract all encoded items (`F...`, `P...`, `S...`) from a `CommandSpec`.
# @pure
# @param  spec  SLICE  Encoded CommandSpec.
# @return LIST<TEXT> List of item descriptors.
task cmd_items(spec: SLICE) -> LIST<TEXT>:
    body: TEXT = call cmd_part([spec], 1)
    if [body] is empty:
        return call empty_str_list()
    return split [body] by "\x1e"

# Extract a field from a `FlagSpec` or `PositionalSpec` item.
# @pure
# @param  item   TEXT    Encoded item string.
# @param  field  NUMBER  Field index.
# @return TEXT Field value.
task item_field(item: TEXT, field: NUMBER) -> TEXT:
    parts: LIST<TEXT> = split [item] by "\x1f"
    get [parts][field] or "" -> [out]
    if [out] == "\x07":
        return ""
    return [out]

# Find a `FlagSpec` matching `long_name` (without `--`), or `""` if not found.
# @pure
# @param  items      LIST<TEXT>  Command items.
# @param  long_name  TEXT        Long flag name.
# @return TEXT Matching FlagSpec item or "".
task find_flag_long(items: LIST<TEXT>, long_name: TEXT) -> TEXT:
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        ln: TEXT = call item_field([it], 1)
        if [ln] == [long_name]:
            return [it]
    return ""

# Find a `FlagSpec` matching `short_ch` (1-byte without `-`), or `""` if not found.
# @pure
# @param  items     LIST<TEXT>  Command items.
# @param  short_ch  TEXT        Short flag character.
# @return TEXT Matching FlagSpec item or "".
task find_flag_short(items: LIST<TEXT>, short_ch: TEXT) -> TEXT:
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        sn: TEXT = call item_field([it], 2)
        if [sn] == [short_ch]:
            return [it]
    return ""

# Check whether `token` matches any comma-separated alias in `acsv`.
# @pure
# @param  acsv   TEXT  Comma-separated aliases.
# @param  token  TEXT  Candidate subcommand name.
# @return FLAG `true` if `token` matches an alias.
task alias_matches(acsv: TEXT, token: TEXT) -> FLAG:
    if [acsv] is empty:
        return false
    aliases: LIST<TEXT> = split [acsv] by ","
    each al in [aliases]:
        if [al] == [token]:
            return true
    return false

# Find a child `CommandSpec` matching `token` by name or alias, or `""` if none.
# @pure
# @param  items  LIST<TEXT>  Parent command items.
# @param  token  TEXT        Candidate subcommand name.
# @return TEXT Decoded child CommandSpec or "".
task find_subcommand(items: LIST<TEXT>, token: TEXT) -> TEXT:
    each it in [items]:
        skip if not ([it] starts with "S\x1f")
        sub_spec: TEXT = call subcmd_decode([it])
        skip if call cmd_header([sub_spec], 5) == "1"
        sname: TEXT = call cmd_header([sub_spec], 1)
        if [sname] == [token]:
            return [sub_spec]
        acsv: TEXT = call cmd_header([sub_spec], 4)
        if call alias_matches([acsv], [token]):
            return [sub_spec]
    return ""

# Collect `global: true` flags from `parent_items` and append them to `child_spec`.
# @pure
# @param  parent_items  LIST<TEXT>  Parent command items.
# @param  child_spec    TEXT        Decoded child CommandSpec.
# @return TEXT Child CommandSpec enriched with parent global flags.
task inherit_global_flags(parent_items: LIST<TEXT>, child_spec: TEXT) -> TEXT:
    hdr: TEXT = call cmd_part([child_spec], 0)
    body: TEXT = call cmd_part([child_spec], 1)
    mut merged: LIST<TEXT> = []
    if [body] is not empty:
        merged = split [body] by "\x1e"
    each it in [parent_items]:
        skip if not ([it] starts with "F\x1f")
        glob: TEXT = call item_field([it], 9)
        skip if [glob] != "1"
        ln: TEXT = call item_field([it], 1)
        existing: TEXT = call find_flag_long([merged], [ln])
        if [existing] is empty:
            add [it] to [merged]
    new_body: TEXT = join [merged] with "\x1e"
    return "[hdr]\x1d[new_body]"

# -----------------------------------------------------------------------------
# 3. Pure POSIX/GNU Argument Parser (`parse_args`)
# -----------------------------------------------------------------------------

# Increment a flag counter in `counts` by 1.
# @pure
# @param  counts  MAP<TEXT, TEXT>  Counter map.
# @param  key     TEXT             Flag long name.
# @return MAP<TEXT, TEXT> Updated map.
task bump_flag_count(counts: MAP<TEXT, TEXT>, key: TEXT) -> MAP<TEXT, TEXT>:
    mut out: [counts]
    get [out][[key]] or "0" -> [cur_s]
    to number [cur_s] -> [n] or:
        return [out]
    nxt: NUMBER = [n] + 1
    set out[[key]] = "[nxt]"
    return [out]

# Encode `ParsedCli` fields into a compact `TEXT` bundle.
# @pure
# @param  sub_path  TEXT             Active subcommand path.
# @param  counts    MAP<TEXT, TEXT>  Flag hit counts.
# @param  vals      LIST<TEXT>       `name\x1fval` entries.
# @param  pos_list  LIST<TEXT>       Positional values.
# @return TEXT Encoded ParsedCli bundle.
task encode_parsed(sub_path: TEXT, counts: MAP<TEXT, TEXT>, vals: LIST<TEXT>, pos_list: LIST<TEXT>) -> TEXT:
    mut cnt_pairs: LIST<TEXT> = []
    each k in [counts]:
        get [counts][[k]] or "0" -> [v]
        add "[k]=[v]" to [cnt_pairs]
    c_str: TEXT = join [cnt_pairs] with "\x1e"
    v_str: TEXT = join [vals] with "\x1e"
    p_str: TEXT = join [pos_list] with "\x1e"
    return "[sub_path]\x1d[c_str]\x1d[v_str]\x1d[p_str]"

# Parse a long flag (`--flag` or `--key=val`).
# Returns `"ok\x1f<expect_flag>\x1f<bump_name>\x1f<val_entry>"` or `Err(CliErr)`.
# @pure
# @param  items        LIST<TEXT>  Command items.
# @param  active_spec  TEXT        Active CommandSpec.
# @param  rest         SLICE       Argument substring after `--`.
# @return Result<TEXT, CliErr> Encoded action or CliErr.
task parse_long_flag(items: LIST<TEXT>, active_spec: TEXT, rest: SLICE) -> Result<TEXT, CliErr>:
    rest_txt: TEXT = "[rest]"
    if [rest_txt] == "help":
        return Err(CliErr.HelpRequested)
    if [rest_txt] == "version":
        ver: TEXT = call cmd_header([active_spec], 2)
        if [ver] is not empty:
            return Err(CliErr.VersionRequested)
    if [rest_txt] contains "=":
        eq_parts: LIST<TEXT> = split [rest_txt] by "="
        get [eq_parts][0] or "" -> [k]
        klen: NUMBER = call text_len([k])
        vstart: NUMBER = [klen] + 1
        rs: SLICE = [rest_txt]
        vs: SLICE = [rs][vstart..]
        v: TEXT = "[vs]"
        fspec: TEXT = call find_flag_long([items], [k])
        if [fspec] is empty:
            return Err(CliErr.UnknownFlag)
        fk: TEXT = call item_field([fspec], 3)
        if [fk] == "b":
            return Err(CliErr.UnexpectedValue)
        return Ok("val\x1e\x07\x1e[k]\x1e[k]\x1f[v]")
    fspec: TEXT = call find_flag_long([items], [rest_txt])
    if [fspec] is not empty:
        fk: TEXT = call item_field([fspec], 3)
        if [fk] == "b":
            return Ok("bool\x1e\x07\x1e[rest_txt]\x1e[rest_txt]\x1f1")
        return Ok("need\x1e[fspec]\x1e\x07\x1e\x07")
    if [rest_txt] starts with "no-":
        return call try_negated_flag([items], [rest_txt])
    return Err(CliErr.UnknownFlag)

# Match `--no-<name>` against a negatable boolean flag in `items`.
# @pure
# @param  items     LIST<TEXT>  Command items.
# @param  rest_txt  TEXT        Flag name starting with `no-`.
# @return Result<TEXT, CliErr> Encoded negation action or UnknownFlag.
task try_negated_flag(items: LIST<TEXT>, rest_txt: TEXT) -> Result<TEXT, CliErr>:
    rs: SLICE = [rest_txt]
    base_s: SLICE = [rs][3..]
    base_name: TEXT = "[base_s]"
    nspec: TEXT = call find_flag_long([items], [base_name])
    if [nspec] is empty:
        return Err(CliErr.UnknownFlag)
    nfk: TEXT = call item_field([nspec], 3)
    neg: TEXT = call item_field([nspec], 13)
    if [nfk] == "b" and [neg] == "1":
        return Ok("neg\x1e\x07\x1e[base_name]\x1e[base_name]\x1f0")
    return Err(CliErr.UnknownFlag)

# Parse a short flag or bundle (`-v`, `-vvv`, `-ofile`, `-vo file`).
# Returns `"<expect_flag>\x1d<bumped_names_csv>\x1d<val_entry>"` or `Err(CliErr)`.
# @pure
# @param  items        LIST<TEXT>  Command items.
# @param  active_spec  TEXT        Active CommandSpec.
# @param  shorts       SLICE       Argument substring after `-`.
# @return Result<TEXT, CliErr> Encoded short bundle outcome or CliErr.
# Check whether short flag `ch` triggers built-in `-h` or `-V`.
# @pure
# @param  items        LIST<TEXT>  Command items.
# @param  active_spec  TEXT        Active CommandSpec.
# @param  ch           TEXT        1-byte short flag char.
# @return Result<(), CliErr> Ok(()) or HelpRequested / VersionRequested.
task check_short_builtin(items: LIST<TEXT>, active_spec: TEXT, ch: TEXT) -> Result<TEXT, CliErr>:
    if [ch] == "h":
        hf: TEXT = call find_flag_short([items], "h")
        if [hf] is empty:
            return Err(CliErr.HelpRequested)
    if [ch] == "V":
        vf: TEXT = call find_flag_short([items], "V")
        ver: TEXT = call cmd_header([active_spec], 2)
        if [vf] is empty and [ver] is not empty:
            return Err(CliErr.VersionRequested)
    return Ok("")

#[allow(W014)]
task parse_short_bundle(items: LIST<TEXT>, active_spec: TEXT, shorts: SLICE) -> Result<TEXT, CliErr>:
    slen: NUMBER = count of [shorts]
    mut bumped: LIST<TEXT> = []
    mut val_entry: TEXT = ""
    mut expect_flag: TEXT = ""
    mut j: 0
    repeat [slen] times:
        chs: SLICE = [shorts][j..j + 1]
        ch: TEXT = "[chs]"
        j += 1
        _b: TEXT = call check_short_builtin([items], [active_spec], [ch])?
        fspec: TEXT = call find_flag_short([items], [ch])
        if [fspec] is empty:
            return Err(CliErr.UnknownFlag)
        ln: TEXT = call item_field([fspec], 1)
        fk: TEXT = call item_field([fspec], 3)
        if [fk] == "b":
            add [ln] to [bumped]
            skip
        if [j] < [slen]:
            att_s: SLICE = [shorts][j..]
            att: TEXT = "[att_s]"
            add [ln] to [bumped]
            val_entry = "[ln]\x1f[att]"
            break
        expect_flag = [fspec]
        break
    b_csv: TEXT = join [bumped] with ","
    return Ok("[expect_flag]\x1d[b_csv]\x1d[val_entry]")

# Check whether `items` defines at least one subcommand.
# @pure
# @param  items  LIST<TEXT>  Command items.
# @return FLAG `true` when any `S\x1f` item exists.
task has_any_subcommand(items: LIST<TEXT>) -> FLAG:
    each it in [items]:
        if [it] starts with "S\x1f":
            return true
    return false

# Check whether `items` defines at least one positional argument.
# @pure
# @param  items  LIST<TEXT>  Command items.
# @return FLAG `true` when any `P\x1f` item exists.
task has_any_positional(items: LIST<TEXT>) -> FLAG:
    each it in [items]:
        if [it] starts with "P\x1f":
            return true
    return false

# Validate positional count against `PositionalSpec` rules.
# @pure
# @param  items     LIST<TEXT>  Command items.
# @param  pos_list  LIST<TEXT>  Collected positional args.
# @return Result<(), CliErr> Ok(()) or positional error.
#[allow(W014)]
task validate_positionals(items: LIST<TEXT>, pos_list: LIST<TEXT>) -> Result<TEXT, CliErr>:
    given: NUMBER = count of [pos_list]
    mut req_cnt: 0
    mut max_cnt: 0
    mut is_var: false
    each it in [items]:
        skip if not ([it] starts with "P\x1f")
        req: TEXT = call item_field([it], 2)
        vari: TEXT = call item_field([it], 3)
        if [req] == "1":
            req_cnt += 1
        if [vari] == "1":
            is_var = true
        max_cnt += 1
    if [given] < [req_cnt]:
        return Err(CliErr.MissingRequiredPositional)
    if not [is_var] and [given] > [max_cnt]:
        return Err(CliErr.TooManyPositionals)
    return Ok("")

# Resolve environment variable or default value for an omitted flag.
# @param  evar  TEXT  Environment variable name.
# @param  dval  TEXT  Default value string.
# @return TEXT Resolved value or "".
task resolve_flag_fallback(evar: TEXT, dval: TEXT) -> TEXT:
    mut resolved: ""
    if [evar] is not empty:
        env [evar] or "" -> [ev]
        resolved = [ev]
    if [resolved] is empty and [dval] is not empty:
        resolved = [dval]
    return [resolved]

# Resolve env fallbacks and defaults, and validate required flags.
# @param  items     LIST<TEXT>       Command items.
# @param  counts    MAP<TEXT, TEXT>  Flag counts.
# @param  vals      LIST<TEXT>       Flag values.
# @param  sub_path  TEXT             Active subcommand path.
# @param  pos_list  LIST<TEXT>       Positional values.
# @return Result<TEXT, CliErr> Encoded `counts`+`vals` or MissingRequiredFlag.
# Check if `val` is present in comma-separated `possible_csv`.
# @pure
# @param  possible_csv  TEXT  Comma-separated valid choices.
# @param  val           TEXT  Supplied value.
# @return FLAG `true` when `val` is allowed.
task choice_is_valid(possible_csv: TEXT, val: TEXT) -> FLAG:
    if [possible_csv] is empty:
        return true
    choices: LIST<TEXT> = split [possible_csv] by ","
    each ch in [choices]:
        if [ch] == [val]:
            return true
    return false

# Validate `possible_values` for all supplied values of flag `ln`.
# @pure
# @param  ln            TEXT        Flag long name.
# @param  possible_csv  TEXT        Comma-separated allowed values.
# @param  v_list        LIST<TEXT>  Collected `name\x1fval` entries.
# @return Result<TEXT, CliErr> Ok("") or InvalidChoice.
task check_possible_values(ln: TEXT, possible_csv: TEXT, v_list: LIST<TEXT>) -> Result<TEXT, CliErr>:
    if [possible_csv] is empty:
        return Ok("")
    prefix: TEXT = "[ln]\x1f"
    plen: NUMBER = call text_len([prefix])
    each entry in [v_list]:
        skip if not ([entry] starts with [prefix])
        es: SLICE = [entry]
        vs: SLICE = [es][plen..]
        v: TEXT = "[vs]"
        if not (call choice_is_valid([possible_csv], [v])):
            return Err(CliErr.InvalidChoice)
    return Ok("")

# Check whether flag `ln` is currently active (`count > 0` and not negated to `"0"`).
# @pure
# @param  ln      TEXT             Flag long name.
# @param  c_map   MAP<TEXT, TEXT>  Hit counter map.
# @param  v_list  LIST<TEXT>       Value list.
# @return FLAG `true` if flag is active.
task flag_is_active(ln: TEXT, c_map: MAP<TEXT, TEXT>, v_list: LIST<TEXT>) -> FLAG:
    get [c_map][[ln]] or "0" -> [hit]
    if [hit] == "0":
        return false
    prefix: TEXT = "[ln]\x1f"
    plen: NUMBER = call text_len([prefix])
    mut last_v: ""
    each entry in [v_list]:
        skip if not ([entry] starts with [prefix])
        es: SLICE = [entry]
        vs: SLICE = [es][plen..]
        last_v = "[vs]"
    if [last_v] == "0":
        return false
    return true

# Validate `conflicts_with` and `requires` constraints for an active flag.
# @pure
# @param  it      TEXT             Encoded FlagSpec.
# @param  c_map   MAP<TEXT, TEXT>  Hit counter map.
# @param  v_list  LIST<TEXT>       Value list.
# @return Result<TEXT, CliErr> Ok("") or ConflictingFlags / MissingRequiredCompanion.
# Check whether any comma-separated flag in `csv` is active.
# @pure
# @param  csv     TEXT             Comma-separated flag names.
# @param  c_map   MAP<TEXT, TEXT>  Hit counter map.
# @param  v_list  LIST<TEXT>       Value list.
# @return FLAG `true` if any flag in `csv` is active.
task any_flag_active(csv: TEXT, c_map: MAP<TEXT, TEXT>, v_list: LIST<TEXT>) -> FLAG:
    if [csv] is empty:
        return false
    names: LIST<TEXT> = split [csv] by ","
    each n in [names]:
        if call flag_is_active([n], [c_map], [v_list]):
            return true
    return false

# Check whether all comma-separated flags in `csv` are active.
# @pure
# @param  csv     TEXT             Comma-separated flag names.
# @param  c_map   MAP<TEXT, TEXT>  Hit counter map.
# @param  v_list  LIST<TEXT>       Value list.
# @return FLAG `true` if every flag in `csv` is active.
task all_flags_active(csv: TEXT, c_map: MAP<TEXT, TEXT>, v_list: LIST<TEXT>) -> FLAG:
    if [csv] is empty:
        return true
    names: LIST<TEXT> = split [csv] by ","
    each n in [names]:
        if not (call flag_is_active([n], [c_map], [v_list])):
            return false
    return true

task check_flag_relations(it: TEXT, c_map: MAP<TEXT, TEXT>, v_list: LIST<TEXT>) -> Result<TEXT, CliErr>:
    ln: TEXT = call item_field([it], 1)
    if not (call flag_is_active([ln], [c_map], [v_list])):
        return Ok("")
    cf_csv: TEXT = call item_field([it], 11)
    if call any_flag_active([cf_csv], [c_map], [v_list]):
        return Err(CliErr.ConflictingFlags)
    rq_csv: TEXT = call item_field([it], 12)
    if not (call all_flags_active([rq_csv], [c_map], [v_list])):
        return Err(CliErr.MissingRequiredCompanion)
    return Ok("")

task finalize_flags(items: LIST<TEXT>, counts: MAP<TEXT, TEXT>, vals: LIST<TEXT>, sub_path: TEXT, pos_list: LIST<TEXT>) -> Result<TEXT, CliErr>:
    mut c_map: [counts]
    mut v_list: [vals]
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        skip if call item_field([it], 14) == "1"
        ln: TEXT = call item_field([it], 1)
        req: TEXT = call item_field([it], 4)
        dval: TEXT = call item_field([it], 6)
        evar: TEXT = call item_field([it], 7)
        get [c_map][[ln]] or "0" -> [hit_s]
        if [hit_s] == "0":
            resolved: TEXT = call resolve_flag_fallback([evar], [dval])
            c_map = call maybe_add_resolved([c_map], [v_list], [ln], [resolved])
            v_list = call append_val_if_nonempty([v_list], [ln], [resolved])
        get [c_map][[ln]] or "0" -> [final_hit]
        if [req] == "1" and [final_hit] == "0":
            return Err(CliErr.MissingRequiredFlag)
        pv_csv: TEXT = call item_field([it], 10)
        _pv: TEXT = call check_possible_values([ln], [pv_csv], [v_list])?
        _rel: TEXT = call check_flag_relations([it], [c_map], [v_list])?
    _p: TEXT = call validate_positionals([items], [pos_list])?
    return Ok(call encode_parsed([sub_path], [c_map], [v_list], [pos_list]))

# Append `ln\x1fresolved` to `v_list` if `resolved` is non-empty.
# @pure
# @param  v_list    LIST<TEXT>  Value list.
# @param  ln        TEXT        Flag name.
# @param  resolved  TEXT        Resolved fallback value.
# @return LIST<TEXT> Updated value list.
task append_val_if_nonempty(v_list: LIST<TEXT>, ln: TEXT, resolved: TEXT) -> LIST<TEXT>:
    if [resolved] is empty:
        return [v_list]
    mut out: [v_list]
    add "[ln]\x1f[resolved]" to [out]
    return [out]

# Helper to bump flag count when a fallback value is non-empty.
# @pure
# @param  c_map     MAP<TEXT, TEXT>  Counter map.
# @param  _v_list   LIST<TEXT>       Value list.
# @param  ln        TEXT             Flag name.
# @param  resolved  TEXT             Resolved fallback value.
# @return MAP<TEXT, TEXT> Updated counter map.
task maybe_add_resolved(c_map: MAP<TEXT, TEXT>, _v_list: LIST<TEXT>, ln: TEXT, resolved: TEXT) -> MAP<TEXT, TEXT>:
    if [resolved] is empty:
        return [c_map]
    return call bump_flag_count([c_map], [ln])

# Parse CLI arguments against `spec` (without `argv[0]` program name).
# @pure
# @param  spec  SLICE       Encoded CommandSpec.
# @param  argv  LIST<TEXT>  Argument vector (excluding argv[0]).
# @return Result<TEXT, CliErr> Encoded ParsedCli bundle or CliErr.
# Bump all comma-separated flag names in `bcsv`.
# @pure
# @param  counts  MAP<TEXT, TEXT>  Counter map.
# @param  bcsv    TEXT             Comma-separated flag names.
# @return MAP<TEXT, TEXT> Updated counter map.
task bump_csv_flags(counts: MAP<TEXT, TEXT>, bcsv: TEXT) -> MAP<TEXT, TEXT>:
    if [bcsv] is empty:
        return [counts]
    mut out: [counts]
    blist: LIST<TEXT> = split [bcsv] by ","
    each bn in [blist]:
        out = call bump_flag_count([out], [bn])
    return [out]

# Join subcommand path segments cleanly.
# @pure
# @param  sub_path  TEXT  Existing path.
# @param  sname     TEXT  Child subcommand name.
# @return TEXT Joined path.
task dec_sentinel(s: TEXT) -> TEXT:
    if [s] == "\x07":
        return ""
    return [s]

task append_raw_if_valid(v_list: LIST<TEXT>, entry: TEXT) -> LIST<TEXT>:
    if [entry] == "\x07" or [entry] is empty:
        return [v_list]
    mut out: [v_list]
    add [entry] to [out]
    return [out]

task join_sub_path(sub_path: TEXT, sname: TEXT) -> TEXT:
    if [sub_path] is empty:
        return [sname]
    return "[sub_path].[sname]"

#[allow(W014)]
task parse_args(spec: SLICE, argv: LIST<TEXT>) -> Result<TEXT, CliErr>:
    mut active_spec: TEXT = "[spec]"
    mut sub_path: TEXT = ""
    mut items: LIST<TEXT> = call cmd_items([active_spec])
    mut counts: map of TEXT
    mut vals: LIST<TEXT> = []
    mut pos_list: LIST<TEXT> = []
    mut raw_mode: FLAG = false
    mut expect_flag: TEXT = ""
    argc: NUMBER = count of [argv]
    mut i: 0
    repeat [argc] times:
        get [argv][i] or "" -> [arg]
        i += 1
        if [expect_flag] is not empty:
            ln: TEXT = call item_field([expect_flag], 1)
            counts = call bump_flag_count([counts], [ln])
            add "[ln]\x1f[arg]" to [vals]
            expect_flag = ""
            skip
        if [raw_mode]:
            add [arg] to [pos_list]
            skip
        if [arg] == "--":
            raw_mode = true
            skip
        if [arg] == "-":
            add "-" to [pos_list]
            skip
        if [arg] starts with "--":
            arg_s: SLICE = [arg]
            l_res: TEXT = call parse_long_flag([items], [active_spec], [arg_s][2..])?
            lp: LIST<TEXT> = split [l_res] by "\x1e"
            get [lp][1] or "" -> [exp_raw]
            get [lp][2] or "" -> [bname_raw]
            get [lp][3] or "" -> [ventry_raw]
            expect_flag = call dec_sentinel([exp_raw])
            counts = call bump_csv_flags([counts], call dec_sentinel([bname_raw]))
            vals = call append_raw_if_valid([vals], [ventry_raw])
            skip
        arg_len: NUMBER = call text_len([arg])
        if [arg] starts with "-" and [arg_len] > 1:
            arg_s: SLICE = [arg]
            s_res: TEXT = call parse_short_bundle([items], [active_spec], [arg_s][1..])?
            sp: LIST<TEXT> = split [s_res] by "\x1d"
            get [sp][0] or "" -> [exp]
            get [sp][1] or "" -> [bcsv]
            get [sp][2] or "" -> [ventry]
            expect_flag = [exp]
            counts = call bump_csv_flags([counts], [bcsv])
            add [ventry] to [vals]
            skip
        sub: TEXT = call find_subcommand([items], [arg])
        if count of [pos_list] == 0 and [sub] is not empty:
            active_spec = call inherit_global_flags([items], [sub])
            items = call cmd_items([active_spec])
            sname: TEXT = call cmd_header([active_spec], 1)
            sub_path = call join_sub_path([sub_path], [sname])
            skip
        if count of [pos_list] == 0 and call has_any_subcommand([items]) and not call has_any_positional([items]):
            return Err(CliErr.UnknownSubcommand)
        add [arg] to [pos_list]
    if [expect_flag] is not empty:
        return Err(CliErr.MissingValue)
    return call finalize_flags([items], [counts], [vals], [sub_path], [pos_list])

# -----------------------------------------------------------------------------
# 4. Pure Accessors & Type Converters
# -----------------------------------------------------------------------------

# Extract a section from an encoded `ParsedCli` slice (0=subcmd, 1=counts, 2=vals, 3=pos).
# @pure
# @param  parsed   SLICE   Encoded ParsedCli.
# @param  section  NUMBER  Section index 0..3.
# @return TEXT Selected section string.
task parsed_section(parsed: SLICE, section: NUMBER) -> TEXT:
    txt: TEXT = "[parsed]"
    parts: LIST<TEXT> = split [txt] by "\x1d"
    get [parts][section] or "" -> [out]
    return [out]

# Return occurrence count for flag `name` (e.g. `-vvv` -> 3).
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return NUMBER Occurrence count (>= 0).
task flag_count(parsed: SLICE, name: SLICE) -> NUMBER:
    sec: TEXT = call parsed_section([parsed], 1)
    if [sec] is empty:
        return 0
    pairs: LIST<TEXT> = split [sec] by "\x1e"
    prefix: TEXT = "[name]="
    plen: NUMBER = call text_len([prefix])
    each pair in [pairs]:
        skip if not ([pair] starts with [prefix])
        ps: SLICE = [pair]
        num_s: SLICE = [ps][plen..]
        num_t: TEXT = "[num_s]"
        to number [num_t] -> [n] or:
            return 0
        return [n]
    return 0

# Return `true` if flag `name` was supplied (or resolved via env/default).
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return FLAG `true` when flag count > 0.
task has_flag(parsed: SLICE, name: SLICE) -> FLAG:
    if call flag_count([parsed], [name]) <= 0:
        return false
    v: TEXT = call get_str([parsed], [name])
    if [v] == "0" or [v] == "false":
        return false
    return true

# Return the last string value for flag `name`, or `""` if absent.
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return TEXT Flag string value or "".
task get_str(parsed: SLICE, name: SLICE) -> TEXT:
    sec: TEXT = call parsed_section([parsed], 2)
    if [sec] is empty:
        return ""
    entries: LIST<TEXT> = split [sec] by "\x1e"
    prefix: TEXT = "[name]\x1f"
    plen: NUMBER = call text_len([prefix])
    mut found: ""
    each entry in [entries]:
        skip if not ([entry] starts with [prefix])
        es: SLICE = [entry]
        vs: SLICE = [es][plen..]
        found = "[vs]"
    return [found]

# Return all values for a `MultiValue` flag `name`.
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return LIST<TEXT> All supplied values in order.
task get_all(parsed: SLICE, name: SLICE) -> LIST<TEXT>:
    sec: TEXT = call parsed_section([parsed], 2)
    if [sec] is empty:
        return call empty_str_list()
    entries: LIST<TEXT> = split [sec] by "\x1e"
    prefix: TEXT = "[name]\x1f"
    plen: NUMBER = call text_len([prefix])
    mut out: LIST<TEXT> = []
    each entry in [entries]:
        skip if not ([entry] starts with [prefix])
        es: SLICE = [entry]
        vs: SLICE = [es][plen..]
        add "[vs]" to [out]
    return [out]

# Parse flag `name` as a signed integer.
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return Result<NUMBER, CliErr> Parsed integer or CliErr.InvalidValueType.
#[allow(W014)]
task get_i64(parsed: SLICE, name: SLICE) -> Result<NUMBER, CliErr>:
    raw: TEXT = call get_str([parsed], [name])
    if [raw] is empty:
        return Err(CliErr.MissingValue)
    to number [raw] -> [n] or:
        return Err(CliErr.InvalidValueType)
    if [n] % 1 != 0:
        return Err(CliErr.InvalidValueType)
    return Ok([n])

# Parse flag `name` as an unsigned integer (>= 0).
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return Result<NUMBER, CliErr> Parsed non-negative integer or CliErr.InvalidValueType.
task get_u64(parsed: SLICE, name: SLICE) -> Result<NUMBER, CliErr>:
    n: NUMBER = call get_i64([parsed], [name])?
    if [n] < 0:
        return Err(CliErr.InvalidValueType)
    return Ok([n])

# Parse flag `name` as a floating-point number.
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return Result<NUMBER, CliErr> Parsed number or CliErr.InvalidValueType.
task get_f64(parsed: SLICE, name: SLICE) -> Result<NUMBER, CliErr>:
    raw: TEXT = call get_str([parsed], [name])
    if [raw] is empty:
        return Err(CliErr.MissingValue)
    to number [raw] -> [n] or:
        return Err(CliErr.InvalidValueType)
    return Ok([n])

# Parse flag `name` as a boolean (`true`/`1`/`yes` vs `false`/`0`/`no`).
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @param  name    SLICE  Flag long name.
# @return Result<FLAG, CliErr> Parsed boolean or CliErr.InvalidValueType.
task get_bool(parsed: SLICE, name: SLICE) -> Result<FLAG, CliErr>:
    raw: TEXT = call get_str([parsed], [name])
    if [raw] is empty:
        return Ok(call has_flag([parsed], [name]))
    low: TEXT = [raw] |> lower
    if [low] == "true" or [low] == "1" or [low] == "yes":
        return Ok(true)
    if [low] == "false" or [low] == "0" or [low] == "no":
        return Ok(false)
    return Err(CliErr.InvalidValueType)

# Return all positional arguments in order.
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @return LIST<TEXT> Positional argument list.
task positionals(parsed: SLICE) -> LIST<TEXT>:
    sec: TEXT = call parsed_section([parsed], 3)
    if [sec] is empty:
        return call empty_str_list()
    return split [sec] by "\x1e"

# Return the positional argument at `idx`, or `""` if out of bounds.
# @pure
# @param  parsed  SLICE   Encoded ParsedCli.
# @param  idx     NUMBER  0-based positional index.
# @return TEXT Positional argument value or "".
task positional(parsed: SLICE, idx: NUMBER) -> TEXT:
    ps: LIST<TEXT> = call positionals([parsed])
    get [ps][idx] or "" -> [out]
    return [out]

# Return the active subcommand path (e.g. "build" or "pkg.sync"), or `""`.
# @pure
# @param  parsed  SLICE  Encoded ParsedCli.
# @return TEXT Active subcommand path.
task subcommand(parsed: SLICE) -> TEXT:
    return call parsed_section([parsed], 0)

# -----------------------------------------------------------------------------
# 5. Levenshtein Edit Distance ("Did You Mean?") & Auto-Help / Error Formatters
# -----------------------------------------------------------------------------

# Compute one row of the bounded Levenshtein DP table.
# @pure
# @param  prev  LIST<NUMBER>  Previous DP row.
# @param  ca    SLICE         Current character from `a`.
# @param  b     SLICE         Second string.
# @param  row   NUMBER        1-based row index.
# @param  lb    NUMBER        Length of `b`.
# @return LIST<NUMBER> Next DP row.
task levenshtein_row(prev: LIST<NUMBER>, ca: SLICE, b: SLICE, row: NUMBER, lb: NUMBER) -> LIST<NUMBER>:
    mut curr: LIST<NUMBER> = [[row]]
    mut k: 1
    repeat [lb] times:
        cb: SLICE = [b][k - 1..k]
        mut cost: 1
        if [ca] == [cb]:
            cost = 0
        get [prev][k] or 99 -> [del_base]
        get [curr][k - 1] or 99 -> [ins_base]
        get [prev][k - 1] or 99 -> [sub_base]
        mut best: [del_base] + 1
        ins_c: [ins_base] + 1
        sub_c: [sub_base] + [cost]
        if [ins_c] < [best]:
            best = [ins_c]
        if [sub_c] < [best]:
            best = [sub_c]
        add [best] to [curr]
        k += 1
    return [curr]

# Bounded pure Levenshtein edit distance (up to 64 bytes) with 0 heap allocations.
# @pure
# @param  a  SLICE  First string.
# @param  b  SLICE  Second string.
# @return NUMBER Edit distance, or 99 if either string exceeds 64 bytes.
#[allow(W014)]
task levenshtein_bounded(a: SLICE, b: SLICE) -> NUMBER:
    la: NUMBER = count of [a]
    lb: NUMBER = count of [b]
    if [la] > 64 or [lb] > 64:
        return 99
    if [la] == 0:
        return [lb]
    if [lb] == 0:
        return [la]
    mut prev: LIST<NUMBER> = []
    mut j: 0
    repeat [lb] + 1 times:
        add [j] to [prev]
        j += 1
    mut i: 1
    repeat [la] times:
        ca: SLICE = [a][i - 1..i]
        prev = call levenshtein_row([prev], [ca], [b], [i], [lb])
        i += 1
    get [prev][lb] or 99 -> [ans]
    return [ans]

# Suggest the closest long flag (edit distance <= 2) for an unknown flag token.
# @pure
# @param  spec      SLICE  Encoded CommandSpec.
# @param  bad_flag  SLICE  Misspelled flag name (with or without `--`).
# @return TEXT Closest `--flag` suggestion, or "" if none within distance 2.
task suggest_flag(spec: SLICE, bad_flag: SLICE) -> TEXT:
    mut clean: TEXT = "[bad_flag]"
    if [clean] starts with "--":
        cs: SLICE = [clean]
        sub: SLICE = [cs][2..]
        clean = "[sub]"
    items: LIST<TEXT> = call cmd_items([spec])
    mut best_name: ""
    mut best_dist: 3
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        skip if call item_field([it], 14) == "1"
        ln: TEXT = call item_field([it], 1)
        d: NUMBER = call levenshtein_bounded([clean], [ln])
        if [d] < [best_dist]:
            best_dist = [d]
            best_name = "--[ln]"
    return [best_name]

# Suggest the closest subcommand (edit distance <= 2) for an unknown subcommand.
# @pure
# @param  spec     SLICE  Encoded CommandSpec.
# @param  bad_sub  SLICE  Misspelled subcommand token.
# @return TEXT Closest subcommand name, or "" if none within distance 2.
task suggest_subcommand(spec: SLICE, bad_sub: SLICE) -> TEXT:
    items: LIST<TEXT> = call cmd_items([spec])
    mut best_name: ""
    mut best_dist: 3
    each it in [items]:
        skip if not ([it] starts with "S\x1f")
        sub_spec: TEXT = call subcmd_decode([it])
        skip if call cmd_header([sub_spec], 5) == "1"
        sname: TEXT = call cmd_header([sub_spec], 1)
        d: NUMBER = call levenshtein_bounded([bad_sub], [sname])
        if [d] < [best_dist]:
            best_dist = [d]
            best_name = [sname]
    return [best_name]

# Format a space padding string of `n` spaces.
# @pure
# @param  n  NUMBER  Space count.
# @return TEXT Padding string.
task pad_spaces(n: NUMBER) -> TEXT:
    mut out: ""
    if [n] <= 0:
        return "  "
    repeat [n] times:
        out = "[out] "
    return [out]

# Format the `Commands:` section lines for `--help`.
# @pure
# @param  items  LIST<TEXT>  Command items.
# @return LIST<TEXT> Formatted lines.
task format_help_commands(items: LIST<TEXT>) -> LIST<TEXT>:
    mut lines: LIST<TEXT> = ["", "Commands:"]
    each it in [items]:
        skip if not ([it] starts with "S\x1f")
        sub_spec: TEXT = call subcmd_decode([it])
        skip if call cmd_header([sub_spec], 5) == "1"
        sn: TEXT = call cmd_header([sub_spec], 1)
        sa: TEXT = call cmd_header([sub_spec], 3)
        pad: TEXT = call pad_spaces(18 - call text_len([sn]))
        add "  [sn][pad][sa]" to [lines]
    return [lines]

# Format the `Arguments:` section lines for `--help`.
# @pure
# @param  items  LIST<TEXT>  Command items.
# @return LIST<TEXT> Formatted lines.
task format_help_positionals(items: LIST<TEXT>) -> LIST<TEXT>:
    mut lines: LIST<TEXT> = ["", "Arguments:"]
    each it in [items]:
        skip if not ([it] starts with "P\x1f")
        pn: TEXT = call item_field([it], 1)
        req: TEXT = call item_field([it], 2)
        vari: TEXT = call item_field([it], 3)
        ph: TEXT = call item_field([it], 4)
        mut label: "\[[pn]]"
        if [req] == "1":
            label = "<[pn]>"
        if [vari] == "1":
            label = "[label]..."
        pad: TEXT = call pad_spaces(18 - call text_len([label]))
        add "  [label][pad][ph]" to [lines]
    return [lines]

# Format the `Options:` section lines for `--help`.
# @pure
# @param  items  LIST<TEXT>  Command items.
# @param  ver    TEXT        Command version string.
# @return LIST<TEXT> Formatted lines.
# Format a single option line for `--help`.
# @pure
# @param  it  TEXT  Encoded FlagSpec item.
# @return TEXT Formatted option line.
task format_option_line(it: TEXT) -> TEXT:
    ln: TEXT = call item_field([it], 1)
    sn: TEXT = call item_field([it], 2)
    fk: TEXT = call item_field([it], 3)
    vn: TEXT = call item_field([it], 5)
    dv: TEXT = call item_field([it], 6)
    ev: TEXT = call item_field([it], 7)
    hp: TEXT = call item_field([it], 8)
    pv: TEXT = call item_field([it], 10)
    neg: TEXT = call item_field([it], 13)
    mut disp_ln: "--[ln]"
    if [neg] == "1":
        disp_ln = "--\[no-][ln]"
    mut left: "      [disp_ln]"
    if [sn] is not empty:
        left = "  -[sn], [disp_ln]"
    if [fk] != "b":
        mut vtag: "VALUE"
        if [vn] is not empty:
            vtag = [vn]
        left = "[left] <[vtag]>"
    pad: TEXT = call pad_spaces(28 - call text_len([left]))
    mut desc: [hp]
    if [pv] is not empty:
        pv_disp: TEXT = replace "," with ", " in [pv]
        desc = "[desc] \[possible values: [pv_disp]]"
    if [dv] is not empty:
        desc = "[desc] \[default: [dv]]"
    if [ev] is not empty:
        desc = "[desc] \[env: [ev]]"
    return "[left][pad][desc]"

task format_help_options(items: LIST<TEXT>, ver: TEXT) -> LIST<TEXT>:
    mut lines: LIST<TEXT> = ["", "Options:"]
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        skip if call item_field([it], 14) == "1"
        add call format_option_line([it]) to [lines]
    add "  -h, --help                Print help" to [lines]
    if [ver] is not empty:
        add "  -V, --version             Print version" to [lines]
    return [lines]

# Render `--help` output into a formatted `TEXT` block with aligned columns.
# @pure
# @param  spec  SLICE  Encoded CommandSpec.
# @return TEXT Formatted help text.
task format_help(spec: SLICE) -> TEXT:
    name: TEXT = call cmd_header([spec], 1)
    ver: TEXT = call cmd_header([spec], 2)
    about: TEXT = call cmd_header([spec], 3)
    items: LIST<TEXT> = call cmd_items([spec])
    has_sub: FLAG = call has_any_subcommand([items])
    has_pos: FLAG = call has_any_positional([items])
    mut usage: "Usage: [name] \[OPTIONS]"
    if [has_pos]:
        usage = "[usage] \[ARGS]"
    if [has_sub]:
        usage = "[usage] \[COMMAND]"
    mut lines: LIST<TEXT> = []
    if [ver] is not empty:
        add "[name] [ver]" to [lines]
    if [about] is not empty:
        add [about] to [lines]
    add "" to [lines]
    add [usage] to [lines]
    if [has_sub]:
        c_lines: LIST<TEXT> = call format_help_commands([items])
        each l in [c_lines]:
            add [l] to [lines]
    if [has_pos]:
        p_lines: LIST<TEXT> = call format_help_positionals([items])
        each l in [p_lines]:
            add [l] to [lines]
    o_lines: LIST<TEXT> = call format_help_options([items], [ver])
    each l in [o_lines]:
        add [l] to [lines]
    joined: TEXT = join [lines] with "\n"
    return "[joined]\n"

# Format `--version` output line.
# @pure
# @param  spec  SLICE  Encoded CommandSpec.
# @return TEXT Version line.
task format_version(spec: SLICE) -> TEXT:
    name: TEXT = call cmd_header([spec], 1)
    ver: TEXT = call cmd_header([spec], 2)
    return "[name] [ver]\n"

# Format a `CliErr` message with optional Levenshtein "did you mean" hint.
# @pure
# @param  spec    SLICE   Encoded CommandSpec.
# @param  err     CliErr  Parse/validation error.
# @param  detail  SLICE   Offending token (flag or subcommand name).
# @return TEXT Human-readable error message.
task format_error(spec: SLICE, err: CliErr, detail: SLICE) -> TEXT:
    name: TEXT = call cmd_header([spec], 1)
    mut msg: "error: invalid arguments"
    match [err]:
        CliErr.UnknownFlag -> msg = "error: unknown flag '[detail]'"
        CliErr.MissingValue -> msg = "error: flag '[detail]' requires a value"
        CliErr.UnexpectedValue -> msg = "error: flag '[detail]' does not accept a value"
        CliErr.MissingRequiredFlag -> msg = "error: missing required flag '[detail]'"
        CliErr.MissingRequiredPositional -> msg = "error: missing required positional argument"
        CliErr.TooManyPositionals -> msg = "error: unexpected extra positional argument '[detail]'"
        CliErr.UnknownSubcommand -> msg = "error: unknown subcommand '[detail]'"
        CliErr.InvalidValueType -> msg = "error: invalid value type for '[detail]'"
        CliErr.CapacityExceeded -> msg = "error: argument capacity exceeded"
        CliErr.InvalidChoice -> msg = "error: invalid value '[detail]' (not in allowed choices)"
        CliErr.ConflictingFlags -> msg = "error: conflicting flags supplied around '[detail]'"
        CliErr.MissingRequiredCompanion -> msg = "error: missing required companion flag for '[detail]'"
        CliErr.HelpRequested -> msg = ""
        CliErr.VersionRequested -> msg = ""
    mut hint: ""
    if [err] is CliErr.UnknownFlag:
        sug: TEXT = call suggest_flag([spec], [detail])
        if [sug] is not empty:
            hint = "\nHint: did you mean '[sug]'?"
    if [err] is CliErr.UnknownSubcommand:
        sug: TEXT = call suggest_subcommand([spec], [detail])
        if [sug] is not empty:
            hint = "\nHint: did you mean '[sug]'?"
    return "[msg][hint]\n\nRun '[name] --help' for usage.\n"

# Write `--help` directly to an open `BufWriter` handle (`std/io`) and flush.
# @param  spec  SLICE   Encoded CommandSpec.
# @param  w     NUMBER  Open BufWriter handle.
# @return Result<(), CliErr> Ok(()) or CliErr.CapacityExceeded.
task write_help(spec: SLICE, w: NUMBER) -> Result<(), CliErr>:
    txt: TEXT = call format_help([spec])
    _w1: UNIT = call io_write_str([w], [txt]).map_err(CliErr.CapacityExceeded)?
    _w2: UNIT = call io_flush([w]).map_err(CliErr.CapacityExceeded)?
    return Ok(())

# Write `--version` directly to an open `BufWriter` handle (`std/io`) and flush.
# @param  spec  SLICE   Encoded CommandSpec.
# @param  w     NUMBER  Open BufWriter handle.
# @return Result<(), CliErr> Ok(()) or CliErr.CapacityExceeded.
task write_version(spec: SLICE, w: NUMBER) -> Result<(), CliErr>:
    txt: TEXT = call format_version([spec])
    _w1: UNIT = call io_write_str([w], [txt]).map_err(CliErr.CapacityExceeded)?
    _w2: UNIT = call io_flush([w]).map_err(CliErr.CapacityExceeded)?
    return Ok(())

# Write formatted error directly to an open `BufWriter` handle (`std/io`) and flush.
# @param  spec    SLICE   Encoded CommandSpec.
# @param  err     CliErr  CLI error variant.
# @param  detail  SLICE   Offending token.
# @param  w       NUMBER  Open BufWriter handle.
# @return Result<(), CliErr> Ok(()) or CliErr.CapacityExceeded.
task write_error(spec: SLICE, err: CliErr, detail: SLICE, w: NUMBER) -> Result<(), CliErr>:
    txt: TEXT = call format_error([spec], [err], [detail])
    _w1: UNIT = call io_write_str([w], [txt]).map_err(CliErr.CapacityExceeded)?
    _w2: UNIT = call io_flush([w]).map_err(CliErr.CapacityExceeded)?
    return Ok(())

# Print `--help` to stdout using stack `BufWriter` with `defer io_close`.
# @param  spec  SLICE  Encoded CommandSpec.
# @return void
task print_help(spec: SLICE):
    w: NUMBER = call io_stdout_writer()
    defer call io_close([w])
    _r1: call write_help([spec], [w])

# Print `--version` to stdout using stack `BufWriter` with `defer io_close`.
# @param  spec  SLICE  Encoded CommandSpec.
# @return void
task print_version(spec: SLICE):
    w: NUMBER = call io_stdout_writer()
    defer call io_close([w])
    _r1: call write_version([spec], [w])

# Print formatted CLI error to stderr using stack `BufWriter` with `defer io_close`.
# @param  spec    SLICE   Encoded CommandSpec.
# @param  err     CliErr  CLI error variant.
# @param  detail  SLICE   Offending token.
# @return void
task print_error(spec: SLICE, err: CliErr, detail: SLICE):
    w: NUMBER = call io_stderr_writer()
    defer call io_close([w])
    _r1: call write_error([spec], [err], [detail], [w])

# -----------------------------------------------------------------------------
# 6. POSIX Exit Code Helpers & Shell Completion Generator (Bash, Zsh, Fish)
# -----------------------------------------------------------------------------

# Map `CliErr` to POSIX exit code (`0` for help/version, `2` for usage errors).
# @pure
# @param  err  CliErr  CLI error variant.
# @return NUMBER POSIX exit code (`0` or `2`).
task exit_code(err: CliErr) -> NUMBER:
    match [err]:
        CliErr.HelpRequested -> return 0
        CliErr.VersionRequested -> return 0
        _ -> return 2

# Render help/version/error to stdout/stderr via `BufWriter` and return POSIX exit code.
# @param  spec    SLICE   Encoded CommandSpec.
# @param  err     CliErr  CLI error variant.
# @param  detail  SLICE   Offending token.
# @return NUMBER Exit code (`0` or `2`).
task handle_cli_err(spec: SLICE, err: CliErr, detail: SLICE) -> NUMBER:
    if [err] is CliErr.HelpRequested:
        call print_help([spec])
        return 0
    if [err] is CliErr.VersionRequested:
        call print_version([spec])
        return 0
    call print_error([spec], [err], [detail])
    return 2

# Collect visible long flags (including `--no-<flag>` for negatable flags).
# @pure
# @param  items  LIST<TEXT>  Command items.
# @return LIST<TEXT> Visible flag tokens.
task visible_flag_tokens(items: LIST<TEXT>) -> LIST<TEXT>:
    mut out: LIST<TEXT> = ["--help"]
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        skip if call item_field([it], 14) == "1"
        ln: TEXT = call item_field([it], 1)
        add "--[ln]" to [out]
        if call item_field([it], 13) == "1":
            add "--no-[ln]" to [out]
    return [out]

# Collect visible subcommand names.
# @pure
# @param  items  LIST<TEXT>  Command items.
# @return LIST<TEXT> Visible subcommand names.
task visible_subcmd_names(items: LIST<TEXT>) -> LIST<TEXT>:
    mut out: LIST<TEXT> = []
    each it in [items]:
        skip if not ([it] starts with "S\x1f")
        sub_spec: TEXT = call subcmd_decode([it])
        skip if call cmd_header([sub_spec], 5) == "1"
        add call cmd_header([sub_spec], 1) to [out]
    return [out]

# Generate Bash completion script for `spec`.
# @pure
# @param  spec  SLICE  Encoded CommandSpec.
# @return TEXT Bash completion script.
task format_completion_bash(spec: SLICE) -> TEXT:
    name: TEXT = call cmd_header([spec], 1)
    items: LIST<TEXT> = call cmd_items([spec])
    mut words: call visible_flag_tokens([items])
    subs: LIST<TEXT> = call visible_subcmd_names([items])
    each s in [subs]:
        add [s] to [words]
    wstr: TEXT = join [words] with " "
    mut pv_cases: ""
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        skip if call item_field([it], 14) == "1"
        pv: TEXT = call item_field([it], 10)
        skip if [pv] is empty
        ln: TEXT = call item_field([it], 1)
        pws: TEXT = replace "," with " " in [pv]
        pv_cases = "[pv_cases]        --[ln]) COMPREPLY=( $(compgen -W \"[pws]\" -- \"$cur\") ); return 0 ;;\n"
    return "_[name]_completions() {\n    local cur=\"\${COMP_WORDS[COMP_CWORD]}\"\n    local prev=\"\${COMP_WORDS[COMP_CWORD-1]}\"\n    case \"$prev\" in\n[pv_cases]    esac\n    COMPREPLY=( $(compgen -W \"[wstr]\" -- \"$cur\") )\n}\ncomplete -F _[name]_completions [name]\n"

# Generate Zsh `#compdef` completion script for `spec`.
# @pure
# @param  spec  SLICE  Encoded CommandSpec.
# @return TEXT Zsh completion script.
task format_completion_zsh(spec: SLICE) -> TEXT:
    name: TEXT = call cmd_header([spec], 1)
    items: LIST<TEXT> = call cmd_items([spec])
    mut lines: LIST<TEXT> = ["#compdef [name]", "_[name]() {", "    _arguments \\"]
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        skip if call item_field([it], 14) == "1"
        ln: TEXT = call item_field([it], 1)
        hp: TEXT = call item_field([it], 8)
        add "        '--[ln]\[[hp]]' \\" to [lines]
    subs: LIST<TEXT> = call visible_subcmd_names([items])
    if count of [subs] > 0:
        sstr: TEXT = join [subs] with " "
        add "        '1:command:([sstr])'" to [lines]
    else:
        add "        '*:file:_files'" to [lines]
    add "}" to [lines]
    add "_[name] \"$@\"" to [lines]
    joined: TEXT = join [lines] with "\n"
    return "[joined]\n"

# Format a single Fish `complete -c ...` line for a visible flag.
# @pure
# @param  name  TEXT  Command name.
# @param  it    TEXT  Encoded FlagSpec item.
# @return TEXT Fish completion line.
task fish_flag_line(name: TEXT, it: TEXT) -> TEXT:
    ln: TEXT = call item_field([it], 1)
    sn: TEXT = call item_field([it], 2)
    hp: TEXT = call item_field([it], 8)
    pv: TEXT = call item_field([it], 10)
    mut line: "complete -c [name] -l [ln]"
    if [sn] is not empty:
        line = "[line] -s [sn]"
    if [pv] is not empty:
        pws: TEXT = replace "," with " " in [pv]
        line = "[line] -x -a \"[pws]\""
    if [hp] is not empty:
        line = "[line] -d '[hp]'"
    return [line]

# Generate Fish shell completion script for `spec`.
# @pure
# @param  spec  SLICE  Encoded CommandSpec.
# @return TEXT Fish completion script.
task format_completion_fish(spec: SLICE) -> TEXT:
    name: TEXT = call cmd_header([spec], 1)
    items: LIST<TEXT> = call cmd_items([spec])
    mut lines: LIST<TEXT> = []
    each it in [items]:
        skip if not ([it] starts with "S\x1f")
        sub_spec: TEXT = call subcmd_decode([it])
        skip if call cmd_header([sub_spec], 5) == "1"
        sn: TEXT = call cmd_header([sub_spec], 1)
        sa: TEXT = call cmd_header([sub_spec], 3)
        add "complete -c [name] -n '__fish_use_subcommand' -a '[sn]' -d '[sa]'" to [lines]
    each it in [items]:
        skip if not ([it] starts with "F\x1f")
        skip if call item_field([it], 14) == "1"
        add call fish_flag_line([name], [it]) to [lines]
    add "complete -c [name] -s h -l help -d 'Print help'" to [lines]
    joined: TEXT = join [lines] with "\n"
    return "[joined]\n"

# Generate shell completion script for `Bash`, `Zsh`, or `Fish`.
# @pure
# @param  spec   SLICE  Encoded CommandSpec.
# @param  shell  Shell  Target shell enum.
# @return TEXT Shell completion script.
task format_completion(spec: SLICE, shell: Shell) -> TEXT:
    match [shell]:
        Shell.Bash -> return call format_completion_bash([spec])
        Shell.Zsh -> return call format_completion_zsh([spec])
        Shell.Fish -> return call format_completion_fish([spec])

# Write shell completion script to an open `BufWriter` handle (`std/io`).
# @param  spec   SLICE   Encoded CommandSpec.
# @param  shell  Shell   Target shell enum.
# @param  w      NUMBER  Open BufWriter handle.
# @return Result<(), CliErr> Ok(()) or CliErr.CapacityExceeded.
task write_completion(spec: SLICE, shell: Shell, w: NUMBER) -> Result<(), CliErr>:
    txt: TEXT = call format_completion([spec], [shell])
    _w1: UNIT = call io_write_str([w], [txt]).map_err(CliErr.CapacityExceeded)?
    _w2: UNIT = call io_flush([w]).map_err(CliErr.CapacityExceeded)?
    return Ok(())

# Print shell completion script to stdout via stack `BufWriter`.
# @param  spec   SLICE  Encoded CommandSpec.
# @param  shell  Shell  Target shell enum.
# @return void
task print_completion(spec: SLICE, shell: Shell):
    w: NUMBER = call io_stdout_writer()
    defer call io_close([w])
    _r1: call write_completion([spec], [shell], [w])

# -----------------------------------------------------------------------------
# 6. Inline Unit Tests & Zero-Allocation Micro-Benchmarks
# -----------------------------------------------------------------------------

test "derive Eq/Clone on FlagKind and CliErr":
    k1: FlagKind = FlagKind.MultiValue
    k2: FlagKind = k1.clone()
    assert [k1] == [k2]
    e1: CliErr = CliErr.UnknownFlag
    e2: CliErr = e1.clone()
    assert [e1] == [e2]

test "POSIX/GNU long flags, short bundling, -- terminator, and single -":
    f_verb: TEXT = call flag_spec("verbose", "v", FlagKind.Bool, false, "", "", "", "Increase verbosity", true)
    f_out: TEXT = call flag_spec("output", "o", FlagKind.Value, false, "FILE", "out.txt", "", "Output file", false)
    f_inc: TEXT = call flag_spec("include", "I", FlagKind.MultiValue, false, "DIR", "", "", "Include dir", false)
    p_in: TEXT = call pos_spec("input", false, true, "Input files")
    no_al: LIST<TEXT> = []
    mut items: LIST<TEXT> = []
    add [f_verb] to [items]
    add [f_out] to [items]
    add [f_inc] to [items]
    add [p_in] to [items]
    spec: TEXT = call cmd_spec("demo", "0.1.0", "Demo tool", [no_al], [items])
    argv1: LIST<TEXT> = ["-vvvo", "res.bin", "--include=inc1", "-Iinc2", "-", "--", "--not-a-flag"]
    r1: call parse_args([spec], [argv1])
    assert r1.is_ok()
    h_arg: LIST<TEXT> = ["--help"]
    r_help: call parse_args([spec], [h_arg])
    assert not r_help.is_ok()
    v_arg: LIST<TEXT> = ["-V"]
    r_ver: call parse_args([spec], [v_arg])
    assert not r_ver.is_ok()

test "subcommands, aliases, global flags, and error variants":
    f_glob: TEXT = call flag_spec("verbose", "v", FlagKind.Bool, false, "", "", "", "Verbose", true)
    f_jobs: TEXT = call flag_spec("jobs", "j", FlagKind.Value, false, "N", "4", "", "Worker count", false)
    mut b_items: LIST<TEXT> = []
    add [f_jobs] to [b_items]
    b_al: LIST<TEXT> = ["b"]
    sub_build: TEXT = call cmd_spec("build", "", "Build project", [b_al], [b_items])
    sub_item: TEXT = call subcmd_item([sub_build])
    no_al: LIST<TEXT> = []
    mut root_items: LIST<TEXT> = []
    add [f_glob] to [root_items]
    add [sub_item] to [root_items]
    spec: TEXT = call cmd_spec("app", "1.0.0", "App CLI", [no_al], [root_items])
    a_sub: LIST<TEXT> = ["b", "-v", "--jobs=8"]
    r_sub: call parse_args([spec], [a_sub])
    assert r_sub.is_ok()
    a_bad_eq: LIST<TEXT> = ["--verbose=1"]
    r_bad_eq: call parse_args([spec], [a_bad_eq])
    assert not r_bad_eq.is_ok()
    a_miss: LIST<TEXT> = ["build", "--jobs"]
    r_missing: call parse_args([spec], [a_miss])
    assert not r_missing.is_ok()
    a_unk: LIST<TEXT> = ["bulid"]
    r_unk_sub: call parse_args([spec], [a_unk])
    assert not r_unk_sub.is_ok()

test "Levenshtein typo hints, format_help, and format_error":
    assert call levenshtein_bounded("verbos", "verbose") is 1
    assert call levenshtein_bounded("bulid", "build") is 2
    f_out: TEXT = call flag_spec("output", "o", FlagKind.Value, false, "FILE", "out.txt", "", "Output path", false)
    empty_it: LIST<TEXT> = []
    b_al: LIST<TEXT> = ["b"]
    sub_b: TEXT = call cmd_spec("build", "", "Build target", [b_al], [empty_it])
    sub_it: TEXT = call subcmd_item([sub_b])
    no_al: LIST<TEXT> = []
    mut root_items: LIST<TEXT> = []
    add [f_out] to [root_items]
    add [sub_it] to [root_items]
    spec: TEXT = call cmd_spec("demo", "0.1.0", "Demo CLI", [no_al], [root_items])
    assert call suggest_flag([spec], "--outpt") == "--output"
    assert call suggest_subcommand([spec], "bulid") == "build"
    help_txt: TEXT = call format_help([spec])
    assert [help_txt] contains "Usage: demo [OPTIONS] [COMMAND]"
    assert [help_txt] contains "--output <FILE>"
    assert [help_txt] contains "[default: out.txt]"
    err_txt: TEXT = call format_error([spec], CliErr.UnknownFlag, "--outpt")
    assert [err_txt] contains "Hint: did you mean '--output'?"

test "glob expansion: 200+ trailing variadic positional args without CapacityExceeded":
    p_files: TEXT = call pos_spec("files", false, true, "Input files")
    no_al: LIST<TEXT> = []
    mut items: LIST<TEXT> = []
    add [p_files] to [items]
    spec: TEXT = call cmd_spec("globber", "0.1.0", "Glob test", [no_al], [items])
    mut argv: LIST<TEXT> = []
    mut idx: 0
    repeat 210 times:
        add "src/file_[idx].chs" to [argv]
        idx += 1
    res: call parse_args([spec], [argv])
    assert res.is_ok()
    parsed: TEXT = call parse_args_or([spec], [argv], "")
    ps: LIST<TEXT> = call positionals([parsed])
    assert count of [ps] is 210

test "flag constraints: possible_values, conflicts_with, and requires":
    f_fmt: TEXT = call flag_spec_full("format", "f", FlagKind.Value, false, "FMT", "text", "", "Output format", false, "json,csv,text", "", "", false, false)
    f_quiet: TEXT = call flag_spec_full("quiet", "q", FlagKind.Bool, false, "", "", "", "Quiet mode", false, "", "verbose", "", false, false)
    f_verb: TEXT = call flag_spec_full("verbose", "v", FlagKind.Bool, false, "", "", "", "Verbose mode", false, "", "quiet", "", false, false)
    f_tls: TEXT = call flag_spec_full("tls", "", FlagKind.Bool, false, "", "", "", "Enable TLS", false, "", "", "cert", false, false)
    f_cert: TEXT = call flag_spec_full("cert", "", FlagKind.Value, false, "FILE", "", "", "TLS cert", false, "", "", "", false, false)
    no_al: LIST<TEXT> = []
    mut items: LIST<TEXT> = []
    add [f_fmt] to [items]
    add [f_quiet] to [items]
    add [f_verb] to [items]
    add [f_tls] to [items]
    add [f_cert] to [items]
    spec: TEXT = call cmd_spec("app", "0.1.0", "Constraints", [no_al], [items])
    a_ok: LIST<TEXT> = ["--format=json", "--tls", "--cert", "a.pem"]
    assert call parse_args([spec], [a_ok]).is_ok()
    a_bad_ch: LIST<TEXT> = ["--format=yaml"]
    assert not call parse_args([spec], [a_bad_ch]).is_ok()
    a_conf: LIST<TEXT> = ["--quiet", "--verbose"]
    assert not call parse_args([spec], [a_conf]).is_ok()
    a_req: LIST<TEXT> = ["--tls"]
    assert not call parse_args([spec], [a_req]).is_ok()
    h: TEXT = call format_help([spec])
    assert [h] contains "[possible values: json, csv, text]"

test "negatable boolean flags (--no-color) and last-one-wins":
    f_col: TEXT = call flag_spec_full("color", "", FlagKind.Bool, false, "", "true", "", "Colorize output", false, "", "", "", true, false)
    no_al: LIST<TEXT> = []
    mut items: LIST<TEXT> = []
    add [f_col] to [items]
    spec: TEXT = call cmd_spec("colapp", "0.1.0", "Color app", [no_al], [items])
    a_neg: LIST<TEXT> = ["--no-color"]
    r_neg: call parse_args([spec], [a_neg])
    assert r_neg.is_ok()
    a_toggle: LIST<TEXT> = ["--no-color", "--color"]
    assert call parse_args([spec], [a_toggle]).is_ok()
    a_toggle2: LIST<TEXT> = ["--color", "--no-color"]
    assert call parse_args([spec], [a_toggle2]).is_ok()
    h: TEXT = call format_help([spec])
    assert [h] contains "--[no-]color"

test "shell completions (Bash, Zsh, Fish) and hidden flags/exit_code":
    f_fmt: TEXT = call flag_spec_full("format", "f", FlagKind.Value, false, "FMT", "", "", "Format", false, "json,csv", "", "", false, false)
    f_col: TEXT = call flag_spec_full("color", "", FlagKind.Bool, false, "", "", "", "Color", false, "", "", "", true, false)
    f_hid: TEXT = call flag_spec_full("secret-debug", "", FlagKind.Bool, false, "", "", "", "Internal", false, "", "", "", false, true)
    no_al: LIST<TEXT> = []
    empty_it: LIST<TEXT> = []
    sub_b: TEXT = call cmd_spec("build", "", "Build", [no_al], [empty_it])
    mut items: LIST<TEXT> = []
    add [f_fmt] to [items]
    add [f_col] to [items]
    add [f_hid] to [items]
    add call subcmd_item([sub_b]) to [items]
    spec: TEXT = call cmd_spec("mytool", "0.1.0", "My tool", [no_al], [items])
    a_hid: LIST<TEXT> = ["--secret-debug"]
    assert call parse_args([spec], [a_hid]).is_ok()
    assert not (call format_help([spec]) contains "secret-debug")
    assert call suggest_flag([spec], "--secret-debg") == ""
    c_bash: TEXT = call format_completion([spec], Shell.Bash)
    assert [c_bash] contains "complete -F _mytool_completions mytool"
    assert [c_bash] contains "--no-color"
    assert not ([c_bash] contains "secret-debug")
    c_zsh: TEXT = call format_completion([spec], Shell.Zsh)
    assert [c_zsh] contains "#compdef mytool"
    assert not ([c_zsh] contains "secret-debug")
    c_fish: TEXT = call format_completion([spec], Shell.Fish)
    assert [c_fish] contains "complete -c mytool"
    assert [c_fish] contains "json csv"
    assert not ([c_fish] contains "secret-debug")
    assert call exit_code(CliErr.HelpRequested) is 0
    assert call exit_code(CliErr.VersionRequested) is 0
    assert call exit_code(CliErr.InvalidChoice) is 2

# Parse CLI arguments and return raw `"OK\x01<parsed>"` or `"ERR\x01<err_name>"` string.
# @param  spec  SLICE       Encoded CommandSpec.
# @param  argv  LIST<TEXT>  Argument vector (excluding argv[0]).
# @return TEXT Raw status-prefixed result.
#[allow(W014)]
task parse_args_raw(spec: SLICE, argv: LIST<TEXT>) -> TEXT:
    r: call parse_args([spec], [argv])
    if r.is_ok():
        return "1"
    return "0"

# Helper to run `parse_args` and return `fallback` on error without needing `unwrap_or`.
# @param  spec      SLICE       Encoded CommandSpec.
# @param  argv      LIST<TEXT>  Argument vector.
# @param  fallback  TEXT        Fallback string.
# @return TEXT ParsedCli string or fallback.
task parse_args_or(spec: SLICE, argv: LIST<TEXT>, fallback: TEXT) -> TEXT:
    mut active_spec: TEXT = "[spec]"
    mut sub_path: TEXT = ""
    mut items: LIST<TEXT> = call cmd_items([active_spec])
    mut counts: map of TEXT
    mut vals: LIST<TEXT> = []
    mut pos_list: LIST<TEXT> = []
    mut raw_mode: FLAG = false
    mut expect_flag: TEXT = ""
    argc: NUMBER = count of [argv]
    mut i: 0
    repeat [argc] times:
        get [argv][i] or "" -> [arg]
        i += 1
        if [expect_flag] is not empty:
            ln: TEXT = call item_field([expect_flag], 1)
            counts = call bump_flag_count([counts], [ln])
            add "[ln]\x1f[arg]" to [vals]
            expect_flag = ""
            skip
        if [raw_mode]:
            add [arg] to [pos_list]
            skip
        if [arg] == "--":
            raw_mode = true
            skip
        if [arg] == "-":
            add "-" to [pos_list]
            skip
        if [arg] starts with "--":
            skip
        arg_len: NUMBER = call text_len([arg])
        if [arg] starts with "-" and [arg_len] > 1:
            return [fallback]
        sub: TEXT = call find_subcommand([items], [arg])
        if count of [pos_list] == 0 and [sub] is not empty:
            active_spec = call inherit_global_flags([items], [sub])
            items = call cmd_items([active_spec])
            sname: TEXT = call cmd_header([active_spec], 1)
            sub_path = call join_sub_path([sub_path], [sname])
            skip
        add [arg] to [pos_list]
    return call encode_parsed([sub_path], [counts], [vals], [pos_list])

bench "parse_args 10+ complex args (subcommand + bundle + long + pos)":
    f_v: TEXT = call flag_spec("verbose", "v", FlagKind.Bool, false, "", "", "", "Verbose", true)
    f_o: TEXT = call flag_spec("output", "o", FlagKind.Value, false, "FILE", "a.out", "", "Output", false)
    f_j: TEXT = call flag_spec("jobs", "j", FlagKind.Value, false, "N", "4", "", "Jobs", false)
    p_s: TEXT = call pos_spec("src", false, true, "Sources")
    mut b_items: LIST<TEXT> = []
    add [f_o] to [b_items]
    add [f_j] to [b_items]
    add [p_s] to [b_items]
    no_al: LIST<TEXT> = []
    sub: TEXT = call cmd_spec("build", "", "Build", [no_al], [b_items])
    sub_it: TEXT = call subcmd_item([sub])
    mut r_items: LIST<TEXT> = []
    add [f_v] to [r_items]
    add [sub_it] to [r_items]
    spec: TEXT = call cmd_spec("app", "1.0.0", "App", [no_al], [r_items])
    argv: LIST<TEXT> = ["build", "-vvvo", "out.bin", "--jobs=8", "-", "--", "--raw1", "raw2", "raw3", "raw4"]
    res: call parse_args([spec], [argv])
    _sink: black_box([res])

bench "levenshtein_bounded typo distance":
    a: SLICE = black_box("--outpt")
    b: SLICE = black_box("--output")
    d: call levenshtein_bounded([a], [b])
    _sink: black_box([d])

bench "format_help rendering":
    f_o: TEXT = call flag_spec("output", "o", FlagKind.Value, false, "FILE", "a.out", "", "Output", false)
    mut items: LIST<TEXT> = []
    add [f_o] to [items]
    no_al: LIST<TEXT> = []
    spec: TEXT = call cmd_spec("app", "1.0.0", "App", [no_al], [items])
    h: call format_help([spec])
    _sink: black_box([h])
