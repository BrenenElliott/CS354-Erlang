%% Networking for one chat node, registered locally as `chat_server`.
%%
%% Peers are other nodes running a chat_server. When any node connects,
%% both sides exchange {hello, Node, Username} / {hello_ack, ...} casts to
%% {chat_server, Node}; only nodes that answer become peers, so plain
%% Erlang nodes are ignored. Events go to the Subscriber pid as
%% {chat_server, Event}:
%%   {peer_up, Node, Username}
%%   {peer_down, Node}
%%   {unreachable, Node}         (a connect/1 to Node failed)
%%   {message, Node, Msg}        (Msg is a chat_store message, dir = in)
-module(chat_server).
-behaviour(gen_server).

-export([start/2, start_link/2, stop/0, connect/1, scan/0, peers/0, send/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-record(state, {username, subscriber, peers = #{}}).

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

%% Sends Text to the peer on Node. Returns the outgoing message (a
%% chat_store message) so the caller can record it:
%%   {ok, Msg} | {error, offline, Msg}   (Msg marked not_delivered)
send(Node, Text) ->
    gen_server:call(?MODULE, {send, Node, Text}).

%%--------------------------------------------------------------------
%% gen_server

init({Username, Subscriber}) ->
    ok = net_kernel:monitor_nodes(true),
    %% Greet nodes we are already connected to.
    [hello(N, Username) || N <- nodes()],
    {ok, #state{username = Username, subscriber = Subscriber}}.

handle_call(peers, _From, S) ->
    {reply, lists:sort(maps:to_list(S#state.peers)), S};
handle_call({send, Node, Text}, _From, #state{username = Me} = S) ->
    Msg = message(out, Me, Text),
    case maps:is_key(Node, S#state.peers) of
        true ->
            gen_server:cast({?MODULE, Node}, {chat_msg, node(), Me, Text}),
            {reply, {ok, Msg}, S};
        false ->
            {reply, {error, offline, chat_store:undelivered(Msg)}, S}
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
    notify({message, Node, message(in, Name, Text)}, S),
    {noreply, S};
handle_cast({hello, Node, Name}, S) ->
    gen_server:cast({?MODULE, Node}, {hello_ack, node(), S#state.username}),
    {noreply, add_peer(Node, Name, S)};
handle_cast({hello_ack, Node, Name}, S) ->
    {noreply, add_peer(Node, Name, S)}.

handle_info({nodeup, Node}, S) ->
    hello(Node, S#state.username),
    {noreply, S};
handle_info({nodedown, Node}, #state{peers = Peers} = S) ->
    case maps:is_key(Node, Peers) of
        true ->
            notify({peer_down, Node}, S),
            {noreply, S#state{peers = maps:remove(Node, Peers)}};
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
            S#state{peers = Peers#{Node => Name}}
    end.

%% Timestamped with local time where it is created (sender for `out`,
%% receiver for `in`).
message(Dir, From, Text) ->
    {_Date, Time} = calendar:local_time(),
    chat_store:message(Dir, From, Text, Time).

notify(Event, #state{subscriber = Sub}) ->
    Sub ! {chat_server, Event}.
