-module(chat_store_tests).
-include_lib("eunit/include/eunit.hrl").

-define(BOB, {direct, 'bob@HOST'}).
-define(CAROL, {direct, 'carol@HOST'}).

msg(Dir, From, Text) ->
    #{dir => Dir, from => From, text => Text, time => {12, 0, 0}}.

%% chat_store public API

new_store_has_empty_history_test() ->
    ?assertEqual([], chat_store:history(?BOB, chat_store:new())).

history_is_oldest_first_and_per_conversation_test() ->
    M1 = msg(in, "bob", "hi"),
    M2 = msg(out, "alice", "hey bob"),
    M3 = msg(in, "carol", "yo"),
    S = lists:foldl(fun({C, M}, Acc) -> chat_store:add_message(C, M, Acc) end,
                    chat_store:new(),
                    [{?BOB, M1}, {?BOB, M2}, {?CAROL, M3}]),
    ?assertEqual([M1, M2], chat_store:history(?BOB, S)),
    ?assertEqual([M3], chat_store:history(?CAROL, S)).

incoming_messages_count_as_unread_outgoing_do_not_test() ->
    S0 = chat_store:new(),
    ?assertEqual(0, chat_store:unread(?BOB, S0)),
    S1 = chat_store:add_message(?BOB, msg(in, "bob", "1"), S0),
    S2 = chat_store:add_message(?BOB, msg(in, "bob", "2"), S1),
    S3 = chat_store:add_message(?BOB, msg(out, "alice", "3"), S2),
    ?assertEqual(2, chat_store:unread(?BOB, S3)),
    ?assertEqual(0, chat_store:unread(?CAROL, S3)).

mark_read_resets_only_that_conversation_test() ->
    S1 = chat_store:add_message(?BOB, msg(in, "bob", "1"), chat_store:new()),
    S2 = chat_store:add_message(?CAROL, msg(in, "carol", "2"), S1),
    S3 = chat_store:mark_read(?BOB, S2),
    ?assertEqual(0, chat_store:unread(?BOB, S3)),
    ?assertEqual(1, chat_store:unread(?CAROL, S3)),
    %% history is untouched by reading
    ?assertEqual(1, length(chat_store:history(?BOB, S3))).

room_and_direct_conversations_are_kept_separate_test() ->
    Room = {room, "general"},
    M1 = msg(in, "bob", "hi room"),
    M2 = msg(in, "bob", "hi alice"),
    S1 = chat_store:add_message(Room, M1, chat_store:new()),
    S2 = chat_store:add_message(?BOB, M2, S1),
    ?assertEqual([M1], chat_store:history(Room, S2)),
    ?assertEqual([M2], chat_store:history(?BOB, S2)),
    ?assertEqual(1, chat_store:unread(Room, chat_store:mark_read(?BOB, S2))).

%% chat_store:message/4 and undelivered/1

message_builds_a_message_test() ->
    ?assertEqual(#{dir => in, from => "bob", text => "hi", time => {9, 5, 0}},
                 chat_store:message(in, "bob", "hi", {9, 5, 0})).

undelivered_messages_are_shown_as_not_delivered_test() ->
    M = chat_store:undelivered(chat_store:message(out, "alice", "hi", {8, 0, 0})),
    ?assertEqual("[08:00] alice: hi (not delivered)",
                 flat(chat_store:format_message(M))).

%% chat_store:format_message/1

format_pads_time_and_shows_sender_test() ->
    M = #{dir => in, from => "bob", text => "hey", time => {9, 5, 59}},
    ?assertEqual("[09:05] bob: hey", flat(chat_store:format_message(M))).

format_keeps_unicode_text_test() ->
    M = #{dir => out, from => "alice", text => "café ☕", time => {23, 59, 0}},
    ?assertEqual("[23:59] alice: café ☕", flat(chat_store:format_message(M))).

format_marks_undelivered_messages_test() ->
    M = #{dir => out, from => "alice", text => "you there?", time => {8, 0, 0},
          status => not_delivered},
    ?assertEqual("[08:00] alice: you there? (not delivered)",
                 flat(chat_store:format_message(M))).

flat(IoData) -> unicode:characters_to_list(IoData).
