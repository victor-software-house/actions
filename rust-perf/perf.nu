# Pure helpers for Gungraun + Valgrind sharded Rust performance checks.

export def env-or [name: string, fallback: string]: nothing -> string {
    let raw = ($env | get -o $name | default "")
    if ($raw | is-empty) { $fallback } else { $raw }
}

def fmt-decimal [val: float, digits: int, plus: string]: nothing -> string {
    let factor = (10 ** $digits)
    let scaled = (($val * $factor) | math round | into int)
    let sign = if $scaled < 0 { "-" } else { $plus }
    let abs_val = ($scaled | math abs)
    let whole = ($abs_val // $factor)
    let frac = ($abs_val mod $factor | into string | fill -a right -c "0" -w $digits)
    $"($sign)($whole).($frac)"
}

export def fmt-fixed [val: float, digits: int = 2]: nothing -> string {
    fmt-decimal $val $digits ""
}

export def fmt-signed [val: float, digits: int = 3]: nothing -> string {
    fmt-decimal $val $digits "+"
}

def sanitize-segment [raw: string]: nothing -> string {
    $raw
    | str replace -a -r '[^A-Za-z0-9._-]' '-'
    | str replace -r '^-+' ''
    | str replace -r '-+$' ''
}

export def validate-shards [raw: string]: nothing -> int {
    if not ($raw =~ '^[0-9]+$') {
        error make { msg: $"shards must be an integer between 1 and 16: ($raw)" }
    }
    let n = ($raw | into int)
    if $n < 1 or $n > 16 {
        error make { msg: $"shards must be between 1 and 16: ($n)" }
    }
    $n
}

export def artifact-name [work_dir: string]: nothing -> string {
    let norm = ($work_dir | str replace -r '^\./' '' | str replace -r '/+$' '')
    if ($norm | is-empty) or $norm == "." {
        "perf-binaries"
    } else {
        let safe = (sanitize-segment $norm)
        let suffix = if ($safe | is-empty) { "root" } else { $safe }
        $"perf-binaries-($suffix)"
    }
}

export def parse-shard [spec: string]: nothing -> record<index: int, total: int> {
    let parsed = ($spec | parse -r '^(?<idx>[0-9]+)/(?<total>[0-9]+)$')
    if ($parsed | is-empty) {
        error make { msg: $"invalid SHARD=($spec); expected i/N with 1 <= i <= N" }
    }
    let row = ($parsed | first)
    let idx = ($row.idx | into int)
    let total = ($row.total | into int)
    if $idx < 1 or $idx > $total {
        error make { msg: $"invalid SHARD=($spec); expected i/N with 1 <= i <= N" }
    }
    { index: $idx, total: $total }
}

# The benchmark binaries named in cargo's JSON messages, sorted by name.
export def bench-binaries [messages: string]: nothing -> table<name: string, exe: string> {
    $messages
    | lines
    | where {|line| not ($line | str trim | is-empty) }
    | each {|line| try { $line | from json --strict } catch { null } }
    | where {|doc|
        (
            $doc != null
            and ($doc | get -o reason) == "compiler-artifact"
            and ($doc | get -o target.kind | default []) == ["bench"]
            and ($doc | get -o executable) != null
        )
    }
    | each {|doc| { name: $doc.target.name, exe: $doc.executable } }
    | sort-by name
}

export def parse-bench-ids [list_output: string]: nothing -> list<string> {
    $list_output
    | lines
    | where {|l| $l | str ends-with ": benchmark" }
    | each {|l| $l | str replace -r ': benchmark$' '' }
    | sort
    | uniq
}

export def select-shard [
    benches: list<record<name: string, ids: list<string>>>
    shard: record<index: int, total: int>
]: nothing -> list<record<bench: string, id: string>> {
    let all_items = (
        $benches
        | each {|b|
            $b.ids | each {|id|
                { key: $"($b.name)\t($id)", bench: $b.name, id: $id }
            }
        }
        | flatten
        | sort-by key
    )
    $all_items
    | enumerate
    | where {|e| ($e.index mod $shard.total) == ($shard.index - 1) }
    | each {|e| { bench: $e.item.bench, id: $e.item.id } }
}

export def extract-metrics [jsonl_text: string]: nothing -> record {
    let fallback = {
        tool: "none"
        base_ir: 0.0
        head_ir: 0.0
        cycles: 0.0
        l1_hit: 0.0
        dhat_bytes: 0.0
        dhat_blocks: 0
    }
    let non_empty = ($jsonl_text | lines | where {|l| not ($l | str trim | is-empty) })
    if ($non_empty | is-empty) {
        return $fallback
    }
    let first_doc = try { $non_empty | first | from json } catch { return $fallback }
    let profile = ($first_doc | get -o profiles | default [] | get -o 0 | default {})
    let metrics = ($profile | get -o data.total.metrics | default {})
    {
        tool: ($profile | get -o tool | default "none" | into string)
        base_ir: ($metrics | get -o Ir.values.old | default 0 | into float)
        head_ir: ($metrics | get -o Ir.values.new | default 0 | into float)
        cycles: ($metrics | get -o EstimatedCycles.values.new | default 0 | into float)
        l1_hit: ($metrics | get -o L1HitRate.values.new | default 0 | into float)
        dhat_bytes: ($metrics | get -o TotalBytes.values.new | default 0 | into float)
        dhat_blocks: ($metrics | get -o TotalBlocks.values.new | default 0 | into int)
    }
}

export def format-row [
    bench: string
    id: string
    metrics: record
    status: string
]: nothing -> record {
    let delta = if $metrics.base_ir > 0.0 {
        let pct = (($metrics.head_ir - $metrics.base_ir) * 100.0) / $metrics.base_ir
        $"(fmt-signed $pct 3)%"
    } else {
        "new"
    }
    let base_str = if $metrics.base_ir > 0.0 {
        fmt-fixed ($metrics.base_ir / 1_000_000.0) 2
    } else {
        "n/a"
    }
    let head_str = if $metrics.head_ir > 0.0 {
        fmt-fixed ($metrics.head_ir / 1_000_000.0) 2
    } else {
        "n/a"
    }
    let cycles_str = if $metrics.cycles > 0.0 {
        fmt-fixed ($metrics.cycles / 1_000_000.0) 2
    } else {
        "n/a"
    }
    let l1_str = if $metrics.l1_hit > 0.0 {
        $"(fmt-fixed $metrics.l1_hit 2)%"
    } else {
        "n/a"
    }
    let final_status = if $metrics.tool == "DHAT" and $metrics.dhat_bytes > 0.0 and ($status in ["pass" "new"]) {
        let kib = (fmt-fixed ($metrics.dhat_bytes / 1024.0) 1)
        let detail = "(" + $"dhat ($kib) KiB / ($metrics.dhat_blocks) blocks" + ")"
        $"($status) ($detail)"
    } else {
        $status
    }
    {
        Benchmark: $"`($bench)::($id)`"
        "Base (M Ir)": $base_str
        "Head (M Ir)": $head_str
        Delta: $delta
        "Est. Cycles (M)": $cycles_str
        "L1 Hit %": $l1_str
        Status: $final_status
    }
}

export def render-summary [
    shard: string
    tolerance: string
    cache_sim: bool
    rows: list<record>
]: nothing -> string {
    let params = "(" + $"tolerance ($tolerance)%, cache-sim=($cache_sim)" + ")"
    let table = ($rows | to md --pretty)
    [$"### Rust Perf Shard ($shard) ($params)" "" $table] | str join "\n"
}
