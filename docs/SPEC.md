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
| D3 | Conversations | **One-on-one chats and group rooms.** A conversation is keyed `{direct, Node}` or `{room, Name}`, and that key is used everywhere: `chat_store`, `chat_server:send/2`, the `message` event and the GUI's selection. | One code path for both kinds, so the GUI and store need no branching. |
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
| D18 | Room membership | **Each member keeps its own copy of the member list.** No node owns a room; the sender casts each message directly to every other member. Joining casts `{joined, Room, Me}` to every chat peer, and existing members reply `{member, Room, Them}`. After every hello handshake, each side sends `{member, Room, Me}` for each room it is in. | Distributed Erlang connects every node to every other node, so no relay is needed, and the room lives as long as anyone is in it. The post-handshake step lets nodes that joined before connecting find each other. |
| D19 | Room discovery | **None.** You join a room by typing its name; non-members never learn which rooms exist. | Avoids every node tracking every room. Names are agreed out loud during the demo. |
| D20 | Room history | **Late joiners see only new messages.** Join and leave notices go to the status bar, not the chat history. | Matches D4 and D10; sending old history between peers would need merging. |
| D21 | Members going offline | A member whose node goes down is **dropped from every room** it shared, and must rejoin after coming back. | Rooms live only in memory, so a restarted node starts fresh anyway. |
| D22 | Room UI | Typing `#name` in the Connect box joins or creates a room. Room names follow the username rules. Rooms are listed as `#name` above peers, with unread counts. A **Leave** button is enabled while a room is selected. A room you've left stays listed as `#name (left)` with its history readable. Selecting a room shows `Members: you, …` in the status bar. | Reuses the existing layout (D11) and the offline-peer pattern (D12). |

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

**Rooms**
- Typing `#general` in the Connect box joins `#general`, creating it if no
  one is in it. An invalid room name gives a status-bar message.
- A message sent to a room reaches every other member, and no one else.
  Only you being in the room is fine: the message is stored normally.
- Every member learns of a join or leave, and a member whose node goes down
  is removed from the room for everyone still in it.
- Two nodes that joined the same room before connecting learn about each
  other once they connect.
- After you leave, the room shows as `#general (left)`, its history stays
  readable, and sending to it shows the message with `(not delivered)`.
  Typing `#general` again rejoins it.
- A room message for a room this node is not in is silently dropped.

## 4. Test seams (agreed)

| Seam | Covers | Doesn't cover |
|---|---|---|
| `chat_util:validate_username/1` | Characters, empty names, the 32-character limit | Names already taken (checked at runtime) |
| `chat_util:parse_target/2` | Returns a conversation key: `bob` vs `bob@host` (→ `{direct, Node}`), `#room` (→ `{room, Name}`), whitespace, malformed input and bad room names | Whether the node can be reached |
| `chat_util:find_epmd/1` | Finding epmd in the given directories, and the not-found error | Actually starting epmd, and which directories `chat` passes (install, then PATH) |
| `chat_util:split_node/1`, `node_name/2` | Splitting `bob@HOST` into name and host, and joining them back | |
| `chat:go_online/2` errors raised before any networking | Empty cookie, invalid username | Starting epmd, names already taken, starting distribution |
| `chat_store:message/4`, `undelivered/1` | Building a message, and marking it not delivered | The clock (the time is passed in) |
| `chat_store` API | Order per conversation, unread counting and resetting, conversations kept separate (including a `{room, _}` key alongside a `{direct, _}` one) | How things look in the window |
| `chat_store:format_message/1` | Zero-padded time, Unicode, the not-delivered suffix | wx font rendering |
| `chat_server` API and subscriber events, across real `peer` nodes | Handshake, both directions of messaging, going offline, non-chat nodes, scan, unreachable nodes (`{unreachable, Node}` event) | The GUI, and discovery across machines |
| `chat_server` room API (`join/1`, `leave/1`, `members/1`, `send({room, _}, _)`), across real `peer` nodes | Both sides learn of a join (`room_join`), messages reach members only, leaving (`room_leave`, carrying the member's name; no more delivery), rejoining after a leave, a third member learning of a join, a leave and a node going down, a member's node going down, nodes that joined before connecting or during the handshake, `not_member` | The GUI |
| `chat_gui` | **Not automated**. Checked by hand with 2–3 nodes. | |

## 5. Out of scope (for now)

Persistent history, offline message queueing, delivery acknowledgements,
encryption or authentication beyond the cookie, long names (`-name`),
file transfer, and a supervisor or `.app` file.

## 6. Planned extensions

- **More room features**: invitations, private rooms, a member-list panel,
  room discovery.
- **Persistent history**: a module behind the `chat_store` API (e.g. `dets`).
