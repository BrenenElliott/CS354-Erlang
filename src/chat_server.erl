%% Networking for one chat node, registered locally as `chat_server`.
%%
%% Peers are other nodes running a chat_server. When any node connects,
%% both sides exchange {hello, Node, Username} / {hello_ack, ...} casts to
%% {chat_server, Node}; only nodes that answer become peers, so plain
%% Erlang nodes are ignored.
%%
%% Rooms: each member keeps its own member list. join/1 casts
%% {join, Room, Me, Name} to every peer, and members reply {member, ...};
%% after each handshake both sides send {member, ...} for their rooms.
%% Room messages are cast directly to every other member.
%%
%% Conversations are {direct, Node} or {room, Name}. Events go to the
%% Subscriber pid as {chat_server, Event}:
%%   {peer_up, Node, Username}
%%   {peer_down, Node}
%%   {unreachable, Node}               (a connect/1 to Node failed)
%%   {message, Conv, FromNode, Msg}    (Msg is a chat_store message, dir = in)
%%   {room_join, Room, Node, Username}
%%   {room_leave, Room, Node}          (left, or its node went down)
-module(chat_server).
-behaviour(gen_server).

-export([start/2, start_link/2, stop/0, connect/1, scan/0, peers/0, send/2,
         join/1, leave/1, members/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-record(state, {username, subscriber,
                peers = #{},    %% Node => Username
                rooms = #{}}).  %% Room => #{Node => Username}, rooms we are in

%%--------------------------------------------------------------------
%% API

start(Username, Subscriber) ->
    gen_server:start({local, ?MODULE}, ?MODULE, {Username, Subscriber}, []).

start_link(Username, Subscriber) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, {Username, Subscriber}, []).

stop() ->
    case whereis(?MODULE) of
        undefined -> ok;
        _ -> gen_server:stop(?MODULE)
    end.

%% Returns ok at once. The subscriber later gets {peer_up, ...} if Node is
%% a chat peer, or {unreachable, Node} if it can't be reached.
connect(Node) ->
    gen_server:cast(?MODULE, {connect, Node}).

%% Returns ok at once, then pings every other node registered with epmd on
%% this host. Chat nodes with the same cookie handshake (peer_up); others
%% are silently skipped.
scan() ->
    gen_server:cast(?MODULE, scan).

%% [{Node, Username}] of online chat peers.
peers() ->
    gen_server:call(?MODULE, peers).

%% Sends Text to Conv ({direct, Node} or {room, Room}). Returns the outgoing
%% message (a chat_store message) so the caller can record it:
%%   {ok, Msg} | {error, offline | not_member, Msg}   (Msg marked not_delivered)
send(Conv, Text) ->
    gen_server:call(?MODULE, {send, Conv, Text}).

%% Joins (or creates) Room, a name string. Returns ok at once; the
%% subscriber gets {room_join, Room, Node, Username} for each other member.
join(Room) ->
    gen_server:cast(?MODULE, {join, Room}).

%% Leaves Room. Returns ok at once; the other members get room_leave.
leave(Room) ->
    gen_server:cast(?MODULE, {leave, Room}).

%% [{Node, Username}] of the other members of Room, sorted.
members(Room) ->
    gen_server:call(?MODULE, {members, Room}).

%%--------------------------------------------------------------------
%% gen_server

init({Username, Subscriber}) ->
    ok = net_kernel:monitor_nodes(true),
    %% Greet nodes we are already connected to.
    [hello(N, Username) || N <- nodes()],
    {ok, #state{username = Username, subscriber = Subscriber}}.

handle_call(peers, _From, S) ->
    {reply, lists:sort(maps:to_list(S#state.peers)), S};
handle_call({members, Room}, _From, S) ->
    {reply, lists:sort(maps:to_list(maps:get(Room, S#state.rooms, #{}))), S};
handle_call({send, {direct, Node}, Text}, _From, #state{username = Me} = S) ->
    Msg = message(out, Me, Text),
    case maps:is_key(Node, S#state.peers) of
        true ->
            gen_server:cast({?MODULE, Node}, {chat_msg, node(), Me, Text}),
            {reply, {ok, Msg}, S};
        false ->
            {reply, {error, offline, chat_store:undelivered(Msg)}, S}
    end;
handle_call({send, {room, Room}, Text}, _From, #state{username = Me} = S) ->
    Msg = message(out, Me, Text),
    case S#state.rooms of
        #{Room := Members} ->
            [gen_server:cast({?MODULE, N}, {room_msg, Room, node(), Me, Text})
             || N <- maps:keys(Members)],
            {reply, {ok, Msg}, S};
        _ ->
            {reply, {error, not_member, chat_store:undelivered(Msg)}, S}
    end.

handle_cast({connect, Node}, S) ->
    ping(Node, fun() -> notify({unreachable, Node}, S) end),
    {noreply, S};
handle_cast(scan, S) ->
    {Me, Host} = chat_util:split_node(node()),
    Names = case net_adm:names() of {ok, Ns} -> Ns; {error, _} -> [] end,
    [ping(chat_util:node_name(Name, Host), fun() -> ok end)
     || {Name, _Port} <- Names, Name =/= Me],
    {noreply, S};
handle_cast({chat_msg, Node, Name, Text}, S) ->
    notify({message, {direct, Node}, Node, message(in, Name, Text)}, S),
    {noreply, S};
handle_cast({hello, Node, Name}, S) ->
    gen_server:cast({?MODULE, Node}, {hello_ack, node(), S#state.username}),
    {noreply, add_peer(Node, Name, S)};
handle_cast({hello_ack, Node, Name}, S) ->
    {noreply, add_peer(Node, Name, S)};
handle_cast({join, Room}, #state{rooms = Rooms, username = Me} = S) ->
    [gen_server:cast({?MODULE, N}, {join, Room, node(), Me})
     || N <- maps:keys(S#state.peers)],
    {noreply, S#state{rooms = maps:merge(#{Room => #{}}, Rooms)}};
%% Another node joined Room: if we are in it, add them and say we're here.
handle_cast({join, Room, Node, Name}, S) ->
    case maps:is_key(Room, S#state.rooms) of
        true ->
            gen_server:cast({?MODULE, Node}, {member, Room, node(), S#state.username}),
            {noreply, add_member(Room, Node, Name, S)};
        false ->
            {noreply, S}
    end;
handle_cast({member, Room, Node, Name}, S) ->
    {noreply, add_member(Room, Node, Name, S)};
handle_cast({leave, Room}, #state{rooms = Rooms} = S) ->
    [gen_server:cast({?MODULE, N}, {leave, Room, node()})
     || N <- maps:keys(maps:get(Room, Rooms, #{}))],
    {noreply, S#state{rooms = maps:remove(Room, Rooms)}};
handle_cast({leave, Room, Node}, S) ->
    {noreply, remove_member(Room, Node, S)};
%% Dropped if we aren't in Room (e.g. it was sent just as we left).
handle_cast({room_msg, Room, Node, Name, Text}, S) ->
    case maps:is_key(Room, S#state.rooms) of
        true -> notify({message, {room, Room}, Node, message(in, Name, Text)}, S);
        false -> ok
    end,
    {noreply, S}.

handle_info({nodeup, Node}, S) ->
    hello(Node, S#state.username),
    {noreply, S};
handle_info({nodedown, Node}, #state{peers = Peers} = S) ->
    case maps:is_key(Node, Peers) of
        true ->
            S1 = lists:foldl(fun(Room, Acc) -> remove_member(Room, Node, Acc) end,
                             S, maps:keys(S#state.rooms)),
            notify({peer_down, Node}, S1),
            {noreply, S1#state{peers = maps:remove(Node, Peers)}};
        false ->
            {noreply, S}
    end;
handle_info(_Other, S) ->
    {noreply, S}.

%%--------------------------------------------------------------------
%% internals

%% Pings in its own process: a slow or unreachable node can take seconds,
%% and must not block this server (or its callers). OnPang runs there.
ping(Node, OnPang) ->
    spawn(fun() ->
                  case net_adm:ping(Node) of
                      pong -> ok;
                      pang -> OnPang()
                  end
          end).

hello(Node, Username) ->
    gen_server:cast({?MODULE, Node}, {hello, node(), Username}).

add_peer(Node, Name, #state{peers = Peers} = S) ->
    case maps:is_key(Node, Peers) of
        true -> S;
        false ->
            notify({peer_up, Node, Name}, S),
            %% A new peer may be in our rooms already (joined before we
            %% connected): tell it which rooms we are in.
            %%
            %% These {member, ...} casts need no reply: the peer always
            %% adds us before it can see them. A node's nodeup arrives
            %% before any message over the new connection, so our hello
            %% (sent on nodeup) or hello_ack (sent just before this) reaches
            %% the peer ahead of these casts, and messages between two
            %% processes keep their order. If the peer isn't in Room yet
            %% and drops the cast, its later join goes to us and we reply.
            [gen_server:cast({?MODULE, Node}, {member, Room, node(), S#state.username})
             || Room <- maps:keys(S#state.rooms)],
            S#state{peers = Peers#{Node => Name}}
    end.

%% Adds Node to Room if we are in Room and don't already know Node there.
add_member(Room, Node, Name, #state{rooms = Rooms} = S) ->
    case Rooms of
        #{Room := #{Node := _}} -> S;
        #{Room := Members} ->
            notify({room_join, Room, Node, Name}, S),
            S#state{rooms = Rooms#{Room := Members#{Node => Name}}};
        _ -> S
    end.

remove_member(Room, Node, #state{rooms = Rooms} = S) ->
    case Rooms of
        #{Room := #{Node := _} = Members} ->
            notify({room_leave, Room, Node}, S),
            S#state{rooms = Rooms#{Room := maps:remove(Node, Members)}};
        _ -> S
    end.

%% Timestamped with local time where it is created (sender for `out`,
%% receiver for `in`).
message(Dir, From, Text) ->
    {_Date, Time} = calendar:local_time(),
    chat_store:message(Dir, From, Text, Time).

notify(Event, #state{subscriber = Sub}) ->
    Sub ! {chat_server, Event}.
