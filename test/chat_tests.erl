-module(chat_tests).
-include_lib("eunit/include/eunit.hrl").

%% chat:go_online/2 errors raised before any networking starts, so these
%% never make the test VM distributed.

empty_cookie_is_rejected_test() ->
    ?assertEqual({error, empty_cookie}, chat:go_online("alice", "")).

invalid_username_is_rejected_test() ->
    ?assertEqual({error, bad_chars}, chat:go_online("al ice", "cs354chat")).
