package main

import "core:log"
import "core:os"
import "core:strings"

@(private)
Test_Scope :: enum {
	Isolated,
	Visual,
	Benchmark,
	Live,
}

@(private)
test_focused :: proc() -> bool {
	return(
		len(os.args) == 2 &&
		strings.has_prefix(os.args[1], "-tests:") &&
		!strings.contains(os.args[1], ",") \
	)
}

@(private)
test_available :: proc(available: bool, loc := #caller_location) -> bool {
	if !available {log.infof("WN_CASE %s Shared unavailable", loc.procedure)}
	return available
}

// The shared run discovers cases from the compiled package, including platform
// conditionals. Only the single-test process may touch process-wide state.
@(private)
test_isolated :: proc(
	scope: Test_Scope = .Isolated,
	available := true,
	loc := #caller_location,
) -> bool {
	run := available && test_focused()
	log.infof(
		"WN_CASE %s %v %s",
		loc.procedure,
		scope,
		!available ? "unavailable" : run ? "entered" : "skipped",
	)
	return run
}
