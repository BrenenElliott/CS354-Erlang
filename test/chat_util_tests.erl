-module(chat_util_tests).
-include_lib("eunit/include/eunit.hrl").

%% chat_util:validate_username/1

accepts_letters_digits_underscore_dash_test() ->
    ?assertEqual(ok, chat_util:validate_username("alice")),
    ?assertEqual(ok, chat_util:validate_username("Bob_99-x")).

rejects_empty_name_test() ->
    ?assertEqual({error, empty}, chat_util:validate_username("")).

rejects_disallowed_characters_test() ->
    ?assertEqual({error, bad_chars}, chat_util:validate_username("al ice")),
    ?assertEqual({error, bad_chars}, chat_util:validate_username("bob@host")),
    ?assertEqual({error, bad_chars}, chat_util:validate_username("zoë")).

rejects_names_longer_than_32_test() ->
    ?assertEqual(ok, chat_util:validate_username(lists:duplicate(32, $a))),
    ?assertEqual({error, too_long}, chat_util:validate_username(lists:duplicate(33, $a))).

%% chat_util:parse_target/2

bare_name_gets_local_host_test() ->
    ?assertEqual({ok, {direct, 'bob@DESKTOP'}}, chat_util:parse_target("bob", "DESKTOP")).

full_node_name_is_kept_test() ->
    ?assertEqual({ok, {direct, 'bob@laptop'}}, chat_util:parse_target("bob@laptop", "DESKTOP")).

surrounding_whitespace_is_ignored_test() ->
    ?assertEqual({ok, {direct, 'bob@DESKTOP'}}, chat_util:parse_target("  bob \n", "DESKTOP")).

malformed_input_is_rejected_test() ->
    ?assertMatch({error, _}, chat_util:parse_target("", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target("   ", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target("@laptop", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target("bob@", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target("b ob", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target("a@b@c", "DESKTOP")).

hash_prefix_names_a_room_test() ->
    ?assertEqual({ok, {room, "general"}}, chat_util:parse_target("#general", "DESKTOP")),
    ?assertEqual({ok, {room, "dev_2"}}, chat_util:parse_target("  #dev_2 ", "DESKTOP")).

bad_room_names_are_rejected_test() ->
    ?assertMatch({error, _}, chat_util:parse_target("#", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target("#bad name", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target("#a@b", "DESKTOP")),
    ?assertMatch({error, _}, chat_util:parse_target([$# | lists:duplicate(33, $a)], "DESKTOP")).

%% chat_util:split_node/1 and node_name/2

split_node_gives_name_and_host_test() ->
    ?assertEqual({"bob", "DESKTOP"}, chat_util:split_node('bob@DESKTOP')).

node_name_joins_name_and_host_test() ->
    ?assertEqual('bob@DESKTOP', chat_util:node_name("bob", "DESKTOP")).

%% chat_util:find_epmd/1

%% stdlib's directory ships with every install and never holds epmd.
no_epmd_in_any_dir_is_an_error_test() ->
    ?assertEqual({error, no_epmd}, chat_util:find_epmd([code:lib_dir(stdlib)])).

%% A standard install keeps epmd next to erl in erts-<vsn>/bin.
erts_bin() ->
    filename:join([code:root_dir(), "erts-" ++ erlang:system_info(version), "bin"]).

finds_epmd_in_a_dir_that_has_it_test() ->
    {ok, Path} = chat_util:find_epmd([erts_bin()]),
    ?assertEqual({erts_bin(), "epmd"},
                 {filename:dirname(Path), filename:rootname(filename:basename(Path))}).
