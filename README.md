# CS354 Chat

A peer-to-peer instant messenger written in Erlang with a wxWidgets GUI.
There is no server: every running copy is an Erlang node, and peers talk
to each other directly over Distributed Erlang.

## Requirements

- Erlang/OTP **27 or later** with the `wx` application (included in the standard
  Windows/macOS installers; on Linux install your distro's `erlang-wx`
  package). Nothing else: no rebar3, make or extra libraries.
- `erl` on your PATH.

## Build

From the project root:

```
erl -make
```

This compiles `src/` and `test/` into `ebin/` according to `Emakefile`.

## Run

```
erl -noshell -pa ebin -s chat start
```

A sign-in dialog asks for a **username** (letters, digits, `_`, `-`;
max 32) and a **cookie** (pre-filled with `cs354chat`). Only peers using
the same cookie can see each other, so a different cookie acts like a
private network. Closing the main window quits the app.

To debug with an Erlang shell available, drop `-noshell`:

```
erl -pa ebin -s chat start
```

Shortcut: if the node is already distributed, the dialog is skipped and
the node name is used as the username:

```
erl -noshell -sname alice -setcookie cs354chat -pa ebin -s chat start
```

## Demo: 2–3 users on one computer

1. Build once with `erl -make`.
2. Open three terminals in the project folder and run the **Run** command
   in each.
3. Sign in as `alice`, `bob` and `carol` (same cookie).
4. Each new user scans this computer at sign-in, so everyone appears in
   everyone's list automatically. **Refresh** re-scans.
5. Click a peer, type, and press Enter or **Send**.
   - Unread messages show as `bob (2)`.
   - Close one window: the others show that user as `(offline)`; sending
     to them shows `(not delivered)`.
6. Group chat: type `#general` in the top box and press Enter. Anyone who
   types the same `#general` joins the same room, and the room shows as
   `#general` at the top of the list.
   - Selecting a room shows its members in the status bar.
   - **Leave** (next to Send) leaves the selected room. It stays listed as
     `#general (left)` so you can still read it; type `#general` again to
     rejoin.
   - New members see only messages sent after they joined.

## Group rooms

There's no central server: each member keeps its own list of who's in the
room and sends each message directly to every other member. A room exists
for as long as anyone is in it. Room names follow the username rules. A
user whose app closes is dropped from their rooms and must rejoin.

## Chatting across computers

Type `bob@HOSTNAME` in the **Peer or #room** box and click **Connect**. This uses
Erlang short names, so the host name must resolve between the machines,
and firewalls must allow epmd (TCP 4369) plus Erlang's distribution
ports. Once you are connected to one peer, you are connected to
everyone they are connected to.

## Tests

```
erl -noshell -pa ebin -eval "halt(case eunit:test([chat_util, chat_store, chat_server], [verbose]) of ok -> 0; _ -> 1 end)."
```

`chat_server` tests start real peer nodes with OTP's `peer` module, so
they take a few seconds. To run one module, list just that module,
e.g. `eunit:test([chat_store], [verbose])`.

## Limitations

- History is kept in memory only and is lost when the app quits.
- Messages are not queued for offline peers.
- Rooms can't be discovered: you need to know a room's name to join it.
  There are no invitations, private rooms or member-list panel.
- Security: the cookie is a shared password, not encryption. Any node
  that knows it has full access to yours, so use only on trusted networks.
