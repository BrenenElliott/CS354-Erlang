%% Pure, in-memory message store: history and unread counts per
%% conversation, plus message formatting for display.
%%
%% A conversation key is {direct, Node} (later: {room, Name}).
%% A message is #{dir => in | out, from => string(), text => string(),
%%                time => {H, M, S}, status => not_delivered (optional)}.
-module(chat_store).
-export([message/4, undelivered/1, new/0, add_message/3, history/2, unread/2, mark_read/2,
         format_message/1]).

message(Dir, From, Text, Time) ->
    #{dir => Dir, from => From, text => Text, time => Time}.

undelivered(Msg) ->
    Msg#{status => not_delivered}.

new() ->
    #{history => #{}, unread => #{}}.

add_message(Conv, Msg, #{history := H, unread := U} = S) ->
    %% Stored newest-first; reversed on read.
    H1 = maps:update_with(Conv, fun(L) -> [Msg | L] end, [Msg], H),
    U1 = case Msg of
             #{dir := in} -> maps:update_with(Conv, fun(N) -> N + 1 end, 1, U);
             _ -> U
         end,
    S#{history := H1, unread := U1}.

history(Conv, #{history := H}) ->
    lists:reverse(maps:get(Conv, H, [])).

unread(Conv, #{unread := U}) ->
    maps:get(Conv, U, 0).

mark_read(Conv, #{unread := U} = S) ->
    S#{unread := maps:remove(Conv, U)}.

%% "[HH:MM] from: text" as a flat unicode string.
format_message(#{from := From, text := Text, time := {H, M, _}} = Msg) ->
    Suffix = case Msg of
                 #{status := not_delivered} -> " (not delivered)";
                 _ -> ""
             end,
    lists:flatten(io_lib:format("[~2..0B:~2..0B] ~ts: ~ts~ts",
                                [H, M, From, Text, Suffix])).
