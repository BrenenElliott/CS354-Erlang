%% chat_server across real nodes.
%%
%% The test node ("alice") becomes distributed in setup and runs a
%% chat_server; other chat nodes are started with OTP's `peer` module.
%% Every chat_server reports events to a subscriber pid as
%% {chat_server, Event}; we relay each server's events tagged with who
%% received them, so assertions read "alice saw X" / "bob saw Y".
-module(chat_server_tests).
-include_lib("eunit/include/eunit.hrl").

-define(COOKIE, "cs354test").
-define(WAIT, 3000).

chat_server_test_() ->
    {setup, fun go_online/0,
     {foreach, fun() -> ok end, fun stop_all/1,
      [fun connect_runs_handshake_on_both_sides/1,
       fun messages_are_delivered_both_ways/1,
       fun peer_going_offline_is_reported_and_blocks_sending/1,
       fun non_chat_nodes_are_not_peers/1,
       fun scan_finds_chat_nodes_on_this_host/1,
       fun connecting_to_a_missing_node_is_unreachable/1]}}.

%%--------------------------------------------------------------------
%% Tests

connect_runs_handshake_on_both_sides(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_chat_peer("bob"),
        ?assertEqual(ok, chat_server:connect(Bob)),
        Alice = node(),
        ?assertEqual({peer_up, Bob, "bob"}, saw(alice)),
        ?assertEqual({peer_up, Alice, "alice"}, saw(bob)),
        ?assertEqual([{Bob, "bob"}], chat_server:peers())
    end.

messages_are_delivered_both_ways(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_connected_bob(),
        Alice = node(),
        {ok, Sent} = chat_server:send(Bob, "hi bob ☕"),
        ?assertMatch(#{dir := out, from := "alice", text := "hi bob ☕"}, Sent),
        ?assertMatch({message, Alice, #{dir := in, from := "alice",
                                        text := "hi bob ☕"}}, saw(bob)),
        {ok, _} = erpc:call(Bob, chat_server, send, [Alice, "hey alice"]),
        ?assertMatch({message, Bob, #{dir := in, from := "bob",
                                      text := "hey alice"}}, saw(alice))
    end.

peer_going_offline_is_reported_and_blocks_sending(_) ->
    fun() ->
        start_alice(),
        {Peer, Bob} = start_connected_bob(),
        peer:stop(Peer),
        ?assertEqual({peer_down, Bob}, saw(alice)),
        ?assertEqual([], chat_server:peers()),
        ?assertMatch({error, offline, #{dir := out, text := "still there?",
                                        status := not_delivered}},
                     chat_server:send(Bob, "still there?"))
    end.

non_chat_nodes_are_not_peers(_) ->
    fun() ->
        start_alice(),
        {_, Plain} = start_plain_peer(),
        ?assertEqual(ok, chat_server:connect(Plain)),
        ?assertEqual({nothing_seen_by, alice}, saw(alice)),
        ?assert(lists:member(Plain, nodes())),
        ?assertEqual([], chat_server:peers())
    end.

scan_finds_chat_nodes_on_this_host(_) ->
    fun() ->
        start_alice(),
        %% standard_io connection: bob registers with epmd but is not
        %% connected to us, so only the scan can find him.
        Ebin = filename:dirname(code:which(chat_server)),
        {ok, Peer, Bob} = peer:start(#{name => peer:random_name(),
                                       connection => standard_io,
                                       args => ["-setcookie", ?COOKIE,
                                                "-pa", Ebin]}),
        {ok, _} = peer:call(Peer, chat_server, start, ["bob", relay(bob)]),
        ?assertNot(lists:member(Bob, nodes())),
        ?assertEqual(ok, chat_server:scan()),
        ?assertEqual({peer_up, Bob, "bob"}, saw(alice)),
        peer:stop(Peer)
    end.

connecting_to_a_missing_node_is_unreachable(_) ->
    fun() ->
        start_alice(),
        {_, Host} = chat_util:split_node(node()),
        Ghost = chat_util:node_name("nobody_here", Host),
        ?assertEqual(ok, chat_server:connect(Ghost)),
        ?assertEqual({unreachable, Ghost}, saw(alice))
    end.

%%--------------------------------------------------------------------
%% Fixtures and helpers

go_online() ->
    case is_alive() of
        true -> ok;
        false -> ok = chat:go_online("chat_test_alice", ?COOKIE)
    end.

%% Must be called from the test process itself: eunit runs foreach
%% setup in a different process, so relays created there would forward
%% to the wrong pid.
start_alice() ->
    {ok, _} = chat_server:start("alice", relay(alice)),
    ok.

%% Every other connected node is a peer started by a test: halt them all.
stop_all(_) ->
    chat_server:stop(),
    [erpc:cast(N, erlang, halt, []) || N <- nodes()],
    wait_until_no_nodes(50),
    flush(),
    ok.

wait_until_no_nodes(0) -> ok;
wait_until_no_nodes(N) ->
    case nodes() of
        [] -> ok;
        _ -> timer:sleep(100), wait_until_no_nodes(N - 1)
    end.

%% Starts a peer node that runs a chat_server for Username.
start_chat_peer(Username) ->
    {Peer, Node} = start_plain_peer(),
    %% peer:call/4 needs peer's non-distributed control channel; we use
    %% plain distribution, so go through erpc.
    {ok, _} = erpc:call(Node, chat_server, start,
                        [Username, relay(list_to_atom(Username))]),
    {Peer, Node}.

%% Bob, connected to alice with the handshake already done on both sides.
start_connected_bob() ->
    {Peer, Bob} = start_chat_peer("bob"),
    ok = chat_server:connect(Bob),
    {peer_up, Bob, "bob"} = saw(alice),
    {peer_up, _, "alice"} = saw(bob),
    {Peer, Bob}.

%% Starts a peer node with our code path and cookie but no chat_server.
start_plain_peer() ->
    Ebin = filename:dirname(code:which(chat_server)),
    {ok, Peer, Node} = peer:start(#{name => peer:random_name(),
                                    args => ["-setcookie", ?COOKIE,
                                             "-pa", Ebin]}),
    {Peer, Node}.

%% A local process that forwards {chat_server, Ev} to the test process
%% as {saw, Who, Ev}.
relay(Who) ->
    Test = self(),
    spawn(fun Loop() ->
                  receive {chat_server, Ev} -> Test ! {saw, Who, Ev}, Loop() end
          end).

saw(Who) ->
    receive {saw, Who, Ev} -> Ev
    after ?WAIT -> {nothing_seen_by, Who}
    end.

flush() ->
    receive {saw, _, _} -> flush() after 0 -> ok end.
