# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Peer-to-peer instant messenger in Erlang/OTP with a wx GUI (solo CS354 class
project). Must run with only Erlang installed: no rebar3, no make.

**`docs/SPEC.md` holds the agreed requirements, the decisions with their
reasons, acceptance criteria, test seams and what's out of scope.** Review
code against it. Before adding a feature, update the spec, and agree any
new test seams with the user before writing tests at them.

## Commands

- Build: `erl -make` (uses `Emakefile`; compiles `src/` and `test/` into `ebin/`)
- Run: `erl -noshell -pa ebin -s chat start` (drop `-noshell` for a debug shell)
- Run with login skipped: `erl -noshell -sname alice -setcookie cs354chat -pa ebin -s chat start`
- All tests (exit code reflects result):
  `erl -noshell -pa ebin -eval "halt(case eunit:test([chat_util, chat_store, chat, chat_server], [verbose]) of ok -> 0; _ -> 1 end)."`
- One module: replace the list with e.g. `[chat_store]`. A single test function:
  `eunit:test({chat_store_tests, format_pads_time_and_shows_sender_test})`.

## Architecture

Five modules, minimal OTP (no `.app` file or supervisor by design):

- `chat`: entry point. `start/0` spawns a runner (so `-s` returns and boot
  finishes) that starts `chat_gui` and calls `init:stop()` when it exits.
  `go_online/2` makes the VM a distributed node at runtime: it starts the epmd
  binary, looking first inside the Erlang install (epmd is **not** on PATH on
  Windows) and then on PATH, and returns `{error, no_epmd}` if it can't
  find or start one. It then checks `net_adm:names()` for a taken name (`net_kernel:start` only returns a
  generic `nodistribution` error for that), then calls `net_kernel:start` and
  `erlang:set_cookie`. It is one `maybe` chain (OTP 27+), and all sign-in
  validation, including the empty-cookie check, lives here rather than in the GUI.
- `chat_gui`: a `wx_object` that owns the wx environment, the `chat_store` and
  the peer list. Shows a modal login dialog, then starts `chat_server` with
  **itself as subscriber**, then builds the main frame and runs the first scan.
  The order is safe because subscriber events wait in the mailbox until `init/1`
  returns.
- `chat_server`: a `gen_server` registered locally as `chat_server`, used for
  networking only (it holds no history). It monitors nodes. On `nodeup`
  it casts `{hello, Node, Username}` to `{chat_server, Node}`, and the
  other side replies `hello_ack`. Only nodes that answer become peers, so
  plain Erlang nodes are ignored. It sends `{chat_server, Event}` to the
  subscriber, where Event is `{peer_up, Node, Name}`, `{peer_down, Node}`,
  `{unreachable, Node}` or `{message, Node, Msg}`. `connect/1` and `scan/0`
  are casts that return `ok` at once. Each ping runs in its own spawned
  process, because a ping can block for seconds and must stall neither the
  GUI nor the server. `send/2` returns the outgoing Msg
  (`{ok, Msg}` or `{error, offline, Msg}`), and the caller stores it.
- `chat_store`: pure. Owns the message type (`message/4`, `undelivered/1`),
  history per conversation, unread counts and `format_message/1`.
- `chat_util`: helpers. `validate_username/1`, `parse_peer/2` (`bob` or
  `bob@host`), `split_node/1` and `node_name/2` are pure; use the last two
  for all node-name splitting and joining. `find_epmd/1` returns the first
  epmd in a list of directories, and it reads the filesystem.
- In `chat_gui`, each text box shares its button's wx ID, so Enter and a
  click arrive as the same event. Peer-list items carry their Node as wx
  client data.

The message type is `#{dir => in | out, from, text, time => {H,M,S}, status => not_delivered}`.
Conversations are keyed `{direct, Node}`, and `{room, Name}` is reserved for future group chat.
Everything uses short names (`-sname` / `shortnames`).

## Testing conventions

- TDD with tests only at agreed seams: `chat_util` API, `chat_store` API, and
  `chat_server` API plus subscriber events across real nodes. `chat_gui` has no
  automated tests and is checked by hand.
- `chat_server_tests` makes the test VM distributed itself (`chat:go_online`) and
  starts peers with OTP's `peer` module. Two non-obvious points:
  - `peer:call/4` fails with `noconnection` over a distribution connection, so
    call peers with `erpc:call/4`. The exception is the `standard_io`
    peer in the scan test, which keeps a peer that isn't already connected.
  - eunit runs `foreach` setup in a different process from the test body, so each test
    calls `start_alice()` itself so that relay pids forward to the test process.
- On Windows, a daemonized epmd can inherit a shell pipe and hang `cmd | head`.
  Redirect test output to a file instead of piping it.
