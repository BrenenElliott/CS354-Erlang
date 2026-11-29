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
       fun connecting_to_a_missing_node_is_unreachable/1,
       fun joining_a_room_is_seen_by_both_members/1,
       fun room_messages_reach_members_only/1,
       fun sending_to_a_room_you_are_not_in_is_not_delivered/1,
       fun leaving_a_room_is_seen_and_stops_delivery/1,
       fun member_going_offline_leaves_the_room/1,
       fun members_who_joined_before_connecting_find_each_other/1,
       fun joining_during_the_handshake_finds_existing_members/1,
       fun rejoining_after_leaving_restores_delivery/1,
       fun every_member_learns_of_a_join_and_a_leave/1,
       fun member_going_offline_is_removed_for_every_other_member/1]}}.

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
        {ok, Sent} = chat_server:send({direct, Bob}, "hi bob ☕"),
        ?assertMatch(#{dir := out, from := "alice", text := "hi bob ☕"}, Sent),
        ?assertMatch({message, {direct, Alice}, Alice,
                      #{dir := in, from := "alice", text := "hi bob ☕"}}, saw(bob)),
        {ok, _} = erpc:call(Bob, chat_server, send, [{direct, Alice}, "hey alice"]),
        ?assertMatch({message, {direct, Bob}, Bob,
                      #{dir := in, from := "bob", text := "hey alice"}}, saw(alice))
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
                     chat_server:send({direct, Bob}, "still there?"))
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

joining_a_room_is_seen_by_both_members(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_connected_bob(),
        Alice = node(),
        ?assertEqual(ok, chat_server:join("general")),
        ?assertEqual([], chat_server:members("general")),
        ok = erpc:call(Bob, chat_server, join, ["general"]),
        ?assertEqual({room_join, "general", Bob, "bob"}, saw(alice)),
        ?assertEqual({room_join, "general", Alice, "alice"}, saw(bob)),
        ?assertEqual([{Bob, "bob"}], chat_server:members("general")),
        ?assertEqual([{Alice, "alice"}],
                     erpc:call(Bob, chat_server, members, ["general"]))
    end.

room_messages_reach_members_only(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_connected_bob(),
        start_connected_carol(),
        Alice = node(),
        Room = {room, "general"},
        %% Alone in the room: sending still works.
        ok = chat_server:join("general"),
        ?assertMatch({ok, #{dir := out, text := "anyone?"}},
                     chat_server:send(Room, "anyone?")),
        ok = erpc:call(Bob, chat_server, join, ["general"]),
        {room_join, "general", Bob, "bob"} = saw(alice),
        {room_join, "general", Alice, "alice"} = saw(bob),
        {ok, Sent} = chat_server:send(Room, "hi room"),
        ?assertMatch(#{dir := out, from := "alice", text := "hi room"}, Sent),
        ?assertMatch({message, Room, Alice, #{dir := in, from := "alice",
                                              text := "hi room"}}, saw(bob)),
        ?assertEqual({nothing_seen_by, carol}, saw(carol))
    end.

sending_to_a_room_you_are_not_in_is_not_delivered(_) ->
    fun() ->
        start_alice(),
        ?assertMatch({error, not_member, #{dir := out, text := "hello?",
                                           status := not_delivered}},
                     chat_server:send({room, "nowhere"}, "hello?"))
    end.

leaving_a_room_is_seen_and_stops_delivery(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_bob_in_general(),
        ?assertEqual(ok, erpc:call(Bob, chat_server, leave, ["general"])),
        ?assertEqual({room_leave, "general", Bob}, saw(alice)),
        ?assertEqual([], chat_server:members("general")),
        {ok, _} = chat_server:send({room, "general"}, "bye?"),
        ?assertEqual({nothing_seen_by, bob}, saw(bob)),
        ?assertMatch({error, not_member, _},
                     erpc:call(Bob, chat_server, send, [{room, "general"}, "back?"]))
    end.

member_going_offline_leaves_the_room(_) ->
    fun() ->
        start_alice(),
        {Peer, Bob} = start_bob_in_general(),
        peer:stop(Peer),
        %% Both are reported; their order isn't part of the API.
        ?assertEqual(lists:sort([{peer_down, Bob}, {room_leave, "general", Bob}]),
                     lists:sort([saw(alice), saw(alice)])),
        ?assertEqual([], chat_server:members("general"))
    end.

members_who_joined_before_connecting_find_each_other(_) ->
    fun() ->
        start_alice(),
        %% standard_io connection, as in the scan test, so bob is not
        %% connected to us until we connect.
        Ebin = filename:dirname(code:which(chat_server)),
        {ok, Peer, Bob} = peer:start(#{name => peer:random_name(),
                                       connection => standard_io,
                                       args => ["-setcookie", ?COOKIE,
                                                "-pa", Ebin]}),
        {ok, _} = peer:call(Peer, chat_server, start, ["bob", relay(bob)]),
        ok = peer:call(Peer, chat_server, join, ["general"]),
        ok = chat_server:join("general"),
        ok = chat_server:connect(Bob),
        Alice = node(),
        ?assertEqual({peer_up, Bob, "bob"}, saw(alice)),
        ?assertEqual({room_join, "general", Bob, "bob"}, saw(alice)),
        ?assertEqual({peer_up, Alice, "alice"}, saw(bob)),
        ?assertEqual({room_join, "general", Alice, "alice"}, saw(bob)),
        peer:stop(Peer)
    end.

%% Bob is already in the room; alice joins while their handshake may still
%% be in flight. Whatever the interleaving, both must end up as members.
joining_during_the_handshake_finds_existing_members(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_chat_peer("bob"),
        ok = erpc:call(Bob, chat_server, join, ["general"]),
        ok = chat_server:join("general"),
        Alice = node(),
        ?assertEqual([{peer_up, Bob, "bob"}, {room_join, "general", Bob, "bob"}],
                     lists:sort([saw(alice), saw(alice)])),
        ?assertEqual([{peer_up, Alice, "alice"},
                      {room_join, "general", Alice, "alice"}],
                     lists:sort([saw(bob), saw(bob)])),
        ?assertEqual([{Bob, "bob"}], chat_server:members("general")),
        ?assertEqual([{Alice, "alice"}],
                     erpc:call(Bob, chat_server, members, ["general"]))
    end.

rejoining_after_leaving_restores_delivery(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_bob_in_general(),
        Alice = node(),
        ok = erpc:call(Bob, chat_server, leave, ["general"]),
        {room_leave, "general", Bob} = saw(alice),
        ?assertEqual(ok, erpc:call(Bob, chat_server, join, ["general"])),
        ?assertEqual({room_join, "general", Bob, "bob"}, saw(alice)),
        ?assertEqual({room_join, "general", Alice, "alice"}, saw(bob)),
        {ok, _} = chat_server:send({room, "general"}, "welcome back"),
        ?assertMatch({message, {room, "general"}, Alice,
                      #{dir := in, text := "welcome back"}}, saw(bob))
    end.

every_member_learns_of_a_join_and_a_leave(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_bob_in_general(),
        {_, Carol} = start_connected_carol(),
        Alice = node(),
        ok = erpc:call(Carol, chat_server, join, ["general"]),
        ?assertEqual({room_join, "general", Carol, "carol"}, saw(alice)),
        ?assertEqual({room_join, "general", Carol, "carol"}, saw(bob)),
        ?assertEqual([{room_join, "general", Alice, "alice"},
                      {room_join, "general", Bob, "bob"}],
                     lists:sort([saw(carol), saw(carol)])),
        ok = erpc:call(Carol, chat_server, leave, ["general"]),
        ?assertEqual({room_leave, "general", Carol}, saw(alice)),
        ?assertEqual({room_leave, "general", Carol}, saw(bob)),
        ?assertEqual([{Bob, "bob"}], chat_server:members("general")),
        ?assertEqual([{Alice, "alice"}],
                     erpc:call(Bob, chat_server, members, ["general"]))
    end.

member_going_offline_is_removed_for_every_other_member(_) ->
    fun() ->
        start_alice(),
        {_, Bob} = start_bob_in_general(),
        {CarolPeer, Carol} = start_connected_carol(),
        Alice = node(),
        ok = erpc:call(Carol, chat_server, join, ["general"]),
        {room_join, "general", Carol, "carol"} = saw(alice),
        {room_join, "general", Carol, "carol"} = saw(bob),
        peer:stop(CarolPeer),
        Expected = lists:sort([{peer_down, Carol}, {room_leave, "general", Carol}]),
        ?assertEqual(Expected, lists:sort([saw(alice), saw(alice)])),
        ?assertEqual(Expected, lists:sort([saw(bob), saw(bob)])),
        ?assertEqual([{Bob, "bob"}], chat_server:members("general")),
        ?assertEqual([{Alice, "alice"}],
                     erpc:call(Bob, chat_server, members, ["general"]))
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

%% Connected bob, with alice and bob both in "general" and aware of each
%% other.
start_bob_in_general() ->
    {Peer, Bob} = start_connected_bob(),
    ok = chat_server:join("general"),
    ok = erpc:call(Bob, chat_server, join, ["general"]),
    {room_join, "general", Bob, "bob"} = saw(alice),
    {room_join, "general", _, "alice"} = saw(bob),
    {Peer, Bob}.

%% Carol, connected after bob. Distribution also connects her to bob, so
%% every pair handshakes: we consume all those peer_up events.
start_connected_carol() ->
    {Peer, Carol} = start_chat_peer("carol"),
    ok = chat_server:connect(Carol),
    {peer_up, Carol, "carol"} = saw(alice),
    {peer_up, Carol, "carol"} = saw(bob),
    Seen = lists:sort([saw(carol), saw(carol)]),
    [{peer_up, _, "alice"}, {peer_up, _, "bob"}] = Seen,
    {Peer, Carol}.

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
