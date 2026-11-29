# CS354 Chat: Specification

The agreed requirements for the project, with the reasons behind each
decision. Code review checks against this file; new features should
update it first. `CLAUDE.md` describes how the code currently works.

## 1. Goal and constraints

- A peer-to-peer instant messaging app in Erlang with a GUI built on
  Erlang's graphics system (`wx`).
- Solo class project (CS354) with a ~2-day deadline, so **basic and
  working beats feature-rich**.
- **Only Erlang/OTP (with wx) may be required** to build, run and test.
  No rebar3, make or third-party libraries. **OTP 27 or later** (the code
  uses `maybe` expressions, which are on by default from OTP 27).
- Should run on any OS. It is demoed on **one Windows machine with 2–3
  nodes**.

## 2. Decisions

| # | Topic | Decision | Why |
|---|---|---|---|
| D1 | Transport | **Distributed Erlang**: each app instance is a node, and messages are `gen_server` casts to `{chat_server, Node}`. | Shows off Erlang's strength and needs little networking code. Only safe on trusted networks. |
| D2 | GUI toolkit | **wx** (`wx_object`) | It's the only GUI toolkit that ships with OTP (`gs` was removed). |
| D3 | Conversations | **One-on-one only**, designed so **group rooms** can be added later. | Fits the deadline. |
| D4 | History | **In memory only**, with no size limit. Lost when the app quits. | Persistence can be added later as a separate module. |
| D5 | OTP structure | **Minimal**: a `gen_server` and a `wx_object`, with no `.app` file or supervisor. | Fits the deadline. A supervisor can be added later. |
| D6 | Identity and start-up | A **login dialog** asks for a username, which becomes the node's short name (`alice@HOST`). Distribution starts at runtime, so one launch command works on every OS. | No per-OS launch scripts. |
| D7 | Cookie | **The user enters it** on the login dialog, **pre-filled with `cs354chat`**. Only peers with the same cookie can see each other. | Works like a private-network password, while the default keeps the demo quick. |
| D8 | Discovery | **Both**: an automatic scan of this host's epmd at login (plus a Refresh button), **and** a manual Connect box that accepts `bob` or `bob@HOST`. Connecting and scanning are **asynchronous**: pings run in their own processes, peers arrive as `peer_up` events, and a failed Connect arrives as an `unreachable` event. | The single-machine demo works with no setup, and other machines are still reachable. A ping to an unreachable host can block for seconds, so the window must not wait on it. |
| D9 | Peer filtering | **Hello handshake**: only nodes that answer `hello` / `hello_ack` from a `chat_server` count as peers. | `nodeup` and `net_adm:names()` also report plain Erlang nodes. |
| D10 | Delivery | **Fire-and-forget** (`cast`). A message is marked "not delivered" only if the peer is already known to be offline when sent. Nothing is queued. | Distribution already delivers reliably to connected nodes, so acknowledgements weren't worth the time. |
| D11 | Window layout | **Single window**: Connect field and Refresh button at the top, peer list on the left, history, input and Send on the right, status bar at the bottom. Enter sends. | It extends naturally to rooms, which become extra list entries. |
| D12 | Presence and unread | Offline peers **stay listed** as `name (offline)` so their history remains readable. Unread messages show as `name (N)` until the chat is opened. | |
| D13 | Message display | `[HH:MM] username: text` in local time, with the real username on both sides. Undelivered messages get ` (not delivered)` appended. Unicode is supported. | |
| D14 | Closing | Closing the main window stops the VM (`init:stop()`), and peers see the node go offline. | Behaves like a normal application. |
| D15 | Build | `Emakefile` plus `erl -make`. Sources are in `src/` and `test/`, and output goes to `ebin/`. | Built into Erlang and works the same on every OS. |
| D16 | Tests | EUnit, written test-first, **only at the agreed seams** (section 4). | |
| D17 | Docs | `README.md` for users, `CLAUDE.md` for agents, and this spec. | |

## 3. Functional requirements and acceptance criteria

**Sign-in**
- A username must be 1–32 characters, using only letters, digits, `_` and `-`.
- An invalid username, a name already in use on this host, an empty cookie
  or a networking failure each show an inline error in the dialog, and the
  user can retry without the app crashing.
- Cancelling the dialog quits the app.
- If the VM is already distributed (`erl -sname alice -setcookie …`), the
  dialog is skipped and the node name is used as the username.

**Peers**
- After sign-in, other chat nodes on the same host with the same cookie
  appear in the list without any user action.
- Connect accepts `bob` (this host) or `bob@HOST`. Malformed input, your
  own name, or a node that can't be reached each give a status-bar message.
- Connecting to a non-chat Erlang node never adds it to the list.
- When a peer quits, it shows as `(offline)` in every other client.

**Messaging**
- A message sent to an online peer shows up in their client. It is appended
  to the open chat, or counted as unread if a different chat is open.
- A message sent to an offline peer is shown locally with
  `(not delivered)` and is not sent.
- Opening a chat shows its full history and clears its unread count.

## 4. Test seams (agreed)

| Seam | Covers | Doesn't cover |
|---|---|---|
| `chat_util:validate_username/1` | Characters, empty names, the 32-character limit | Names already taken (checked at runtime) |
| `chat_util:parse_peer/2` | `bob` vs `bob@host`, whitespace, malformed input | Whether the node can be reached |
| `chat_util:find_epmd/1` | Finding epmd in the given directories, and the not-found error | Actually starting epmd, and which directories `chat` passes (install, then PATH) |
| `chat_util:split_node/1`, `node_name/2` | Splitting `bob@HOST` into name and host, and joining them back | |
| `chat:go_online/2` errors raised before any networking | Empty cookie, invalid username | Starting epmd, names already taken, starting distribution |
| `chat_store:message/4`, `undelivered/1` | Building a message, and marking it not delivered | The clock (the time is passed in) |
| `chat_store` API | Order per conversation, unread counting and resetting, conversations kept separate | How things look in the window |
| `chat_store:format_message/1` | Zero-padded time, Unicode, the not-delivered suffix | wx font rendering |
| `chat_server` API and subscriber events, across real `peer` nodes | Handshake, both directions of messaging, going offline, non-chat nodes, scan, unreachable nodes (`{unreachable, Node}` event) | The GUI, and discovery across machines |
| `chat_gui` | **Not automated**. Checked by hand with 2–3 nodes. | |

## 5. Out of scope (for now)

Persistent history, offline message queueing, delivery acknowledgements,
encryption or authentication beyond the cookie, long names (`-name`),
file transfer, and a supervisor or `.app` file.

## 6. Planned extensions

- **Group rooms**: conversation key `{room, Name}`. Rooms appear in the
  peer list, and messages fan out to room members. `chat_store` already
  keys by conversation, so changes should be confined to `chat_server`
  (room membership and fan-out) and `chat_gui` (list entries).
- **Persistent history**: a module behind the `chat_store` API (e.g. `dets`).
