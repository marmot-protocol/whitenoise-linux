# Read one compiled Odin run. A guard returning early is a successful Odin
# procedure, but not a successful test. Reconcile both streams by name.
function reject(message) {
    print "odin: " message > "/dev/stderr"
    bad = 1
}
/ WN_CASE / {
    name = $(NF-2)
    if (name in scope) reject("duplicate guard: " name)
    scope[name] = tolower($(NF-1))
    entry[name] = $NF
    next
}
/Test #[0-9]+ [[:alnum:]_]+\.[[:alnum:]_]+ changed state to / {
    if ($NF == "Successful." || $NF == "Failed.") {
        name = $(NF-4)
        sub(/^[^.]+\./, "", name)
        if (name in result) reject("duplicate result: " name)
        result[name] = $NF == "Successful." ? "passed" : "failed"
        count++
    }
    next
}
/^Finished [0-9]+ tests? in / { finished = $2; next }
{ print > "/dev/stderr" }
END {
    if (!count || count != finished) reject("incomplete run: " (count+0) " results, " (finished+0) " finished")
    for (name in scope) {
        if (!(name in result)) reject("no result for " name)
        if (entry[name] == "unavailable") continue
        if (entry[name] != (want == "" ? "skipped" : "entered")) reject("wrong process for " name)
    }
    if (want != "" && (count != 1 || !(want in result))) {
        reject("did not run " want)
        if (!(want in result)) print want "\tunknown\tnot-run"
    }
    if (expected != "" && scope[want] != expected) reject("missing " expected " entry: " want)
    for (name in result) {
        kind = name in scope ? scope[name] : "shared"
        status = result[name]
        if (status == "passed" && name in scope && entry[name] != "entered") status = entry[name]
        if (status == "failed" || (want != "" && status != "passed")) bad = 1
        print name "\t" kind "\t" status
    }
    exit bad
}
