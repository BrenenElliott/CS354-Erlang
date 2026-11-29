%% wx GUI: login dialog, then the main chat window.
%%
%% This wx_object owns the wx environment. It starts chat_server with
%% itself as subscriber, so network events arrive in handle_info/2 as
%% {chat_server, Event}. It also owns the chat_store (history/unread).
-module(chat_gui).
-behaviour(wx_object).

-include_lib("wx/include/wx.hrl").

-export([start/0]).
-export([init/1, handle_event/2, handle_info/2, handle_call/3,
         handle_cast/2, terminate/2, code_change/3]).

-define(DEFAULT_COOKIE, "cs354chat").
-define(ID_CONNECT, 101).
-define(ID_REFRESH, 102).
-define(ID_SEND, 103).
-define(ID_LEAVE, 104).

-record(state, {frame, peer_list, history, input, connect_input, leave_btn,
                store,                %% chat_store
                peers = #{},          %% Node => #{name, online}
                rooms = #{},          %% Room => joined (boolean)
                selected}).           %% Conv ({direct, Node} | {room, Room}) | undefined

%% {ok, Pid} | {error, cancelled}
start() ->
    case wx_object:start(?MODULE, [], []) of
        {error, _} = Error -> Error;
        Obj -> {ok, wx_object:get_pid(Obj)}
    end.

%%--------------------------------------------------------------------
%% wx_object callbacks

init([]) ->
    wx:new(),
    case login_or_existing_node() of
        {ok, Username} ->
            {ok, _} = chat_server:start_link(Username, self()),
            S = build_window(Username),
            chat_server:scan(),
            {S#state.frame, S};
        cancelled ->
            wx:destroy(),
            {stop, cancelled}
    end.

handle_event(#wx{event = #wxClose{}}, S) ->
    {stop, normal, S};
%% Each text box shares its button's ID, so Enter and a click are one event.
handle_event(#wx{id = ?ID_CONNECT}, S) ->
    {noreply, do_connect(S)};
handle_event(#wx{id = ?ID_REFRESH}, S) ->
    chat_server:scan(),
    status(S, "Scanning this computer for chat peers..."),
    {noreply, S};
handle_event(#wx{id = ?ID_SEND}, S) ->
    {noreply, do_send(S)};
handle_event(#wx{id = ?ID_LEAVE}, S) ->
    {noreply, do_leave(S)};
handle_event(#wx{event = #wxCommand{type = command_listbox_selected,
                                     commandInt = Index}}, S)
  when Index >= 0 ->
    {noreply, select(wxListBox:getClientData(S#state.peer_list, Index), S)};
handle_event(_Ev, S) ->
    {noreply, S}.

handle_info({chat_server, {peer_up, Node, Name}}, S) ->
    status(S, Name ++ " is online."),
    S1 = S#state{peers = (S#state.peers)#{Node => #{name => Name, online => true}}},
    refresh_peer_list(S1),
    {noreply, S1};
handle_info({chat_server, {peer_down, Node}}, #state{peers = Peers} = S) ->
    case Peers of
        #{Node := #{name := Name} = P} ->
            status(S, Name ++ " went offline."),
            S1 = S#state{peers = Peers#{Node := P#{online := false}}},
            refresh_peer_list(S1),
            {noreply, S1};
        _ ->
            {noreply, S}
    end;
handle_info({chat_server, {unreachable, Node}}, S) ->
    status(S, "Could not reach " ++ atom_to_list(Node)
              ++ " (wrong name, or a different cookie?)."),
    {noreply, S};
handle_info({chat_server, {message, Conv, _From, Msg}}, S) ->
    Store = chat_store:add_message(Conv, Msg, S#state.store),
    S1 = S#state{store = Store},
    case S#state.selected of
        Conv ->
            append_line(S1, Msg),
            {noreply, S1#state{store = chat_store:mark_read(Conv, Store)}};
        _ ->
            refresh_peer_list(S1),
            {noreply, S1}
    end;
handle_info({chat_server, {room_join, Room, _Node, Name}}, S) ->
    status(S, Name ++ " joined #" ++ Room ++ "."),
    {noreply, S};
handle_info({chat_server, {room_leave, Room, Node}}, S) ->
    status(S, peer_name(Node, S) ++ " left #" ++ Room ++ "."),
    {noreply, S};
handle_info(_Msg, S) ->
    {noreply, S}.

handle_call(_Req, _From, S) -> {reply, ok, S}.
handle_cast(_Msg, S) -> {noreply, S}.
code_change(_Old, S, _Extra) -> {ok, S}.

terminate(_Reason, _S) ->
    wx:destroy(),
    ok.

%%--------------------------------------------------------------------
%% Login dialog

%% Started as `erl -sname alice -setcookie ...`? Then we are already
%% online: skip the dialog and use the node's name as the username.
login_or_existing_node() ->
    case is_alive() of
        true ->
            {Name, _Host} = chat_util:split_node(node()),
            {ok, Name};
        false ->
            login()
    end.

%% Loops until the user goes online or cancels: {ok, Username} | cancelled
login() ->
    D = wxDialog:new(wx:null(), ?wxID_ANY, "CS354 Chat - Sign in"),
    Top = wxBoxSizer:new(?wxVERTICAL),
    Label = fun(Text) -> wxStaticText:new(D, ?wxID_ANY, Text) end,
    Name = wxTextCtrl:new(D, ?wxID_ANY, [{size, {260, -1}}]),
    Cookie = wxTextCtrl:new(D, ?wxID_ANY, [{value, ?DEFAULT_COOKIE}]),
    Err = wxStaticText:new(D, ?wxID_ANY, ""),
    wxStaticText:setForegroundColour(Err, {200, 0, 0}),
    Flags = [{flag, ?wxEXPAND bor ?wxLEFT bor ?wxRIGHT bor ?wxTOP}, {border, 8}],
    wxSizer:add(Top, Label("Username (letters, digits, _ and -):"), Flags),
    wxSizer:add(Top, Name, Flags),
    wxSizer:add(Top, Label("Cookie (peers must use the same one):"), Flags),
    wxSizer:add(Top, Cookie, Flags),
    wxSizer:add(Top, Err, Flags),
    Buttons = wxDialog:createStdDialogButtonSizer(D, ?wxOK bor ?wxCANCEL),
    wxSizer:add(Top, Buttons, [{flag, ?wxEXPAND bor ?wxALL}, {border, 8}]),
    wxDialog:setSizerAndFit(D, Top),
    wxDialog:centre(D),
    wxWindow:setFocus(Name),
    Result = login_loop(D, Name, Cookie, Err),
    wxDialog:destroy(D),
    Result.

login_loop(D, NameCtrl, CookieCtrl, Err) ->
    case wxDialog:showModal(D) of
        ?wxID_OK ->
            Name = string:trim(wxTextCtrl:getValue(NameCtrl)),
            Cookie = string:trim(wxTextCtrl:getValue(CookieCtrl)),
            case chat:go_online(Name, Cookie) of
                ok ->
                    {ok, Name};
                {error, Reason} ->
                    wxStaticText:setLabel(Err, login_error(Reason)),
                    wxDialog:fit(D),
                    login_loop(D, NameCtrl, CookieCtrl, Err)
            end;
        _ ->
            cancelled
    end.

login_error(empty) -> "Please enter a username.";
login_error(too_long) -> "Usernames can be at most 32 characters.";
login_error(bad_chars) -> "Use only letters, digits, _ and -.";
login_error(name_taken) -> "That name is already in use on this computer.";
login_error(empty_cookie) -> "Please enter a cookie.";
login_error(no_epmd) -> "Could not find or start epmd (Erlang's name server).";
login_error(no_distribution) -> "Could not start networking (epmd failed?).".

%%--------------------------------------------------------------------
%% Main window

build_window(Username) ->
    Title = "CS354 Chat - " ++ atom_to_list(node()),
    F = wxFrame:new(wx:null(), ?wxID_ANY, Title, [{size, {720, 480}}]),
    P = wxPanel:new(F),

    %% Top row: [connect input] [Connect] [Refresh]
    ConnInput = wxTextCtrl:new(P, ?ID_CONNECT, [{style, ?wxTE_PROCESS_ENTER}]),
    wxTextCtrl:setToolTip(ConnInput, "bob  or  bob@HOSTNAME  or  #room"),
    ConnBtn = wxButton:new(P, ?ID_CONNECT, [{label, "Connect"}]),
    RefreshBtn = wxButton:new(P, ?ID_REFRESH, [{label, "Refresh"}]),
    TopRow = wxBoxSizer:new(?wxHORIZONTAL),
    wxSizer:add(TopRow, wxStaticText:new(P, ?wxID_ANY, "Peer or #room:"),
                [{flag, ?wxALIGN_CENTER_VERTICAL bor ?wxRIGHT}, {border, 4}]),
    wxSizer:add(TopRow, ConnInput, [{proportion, 1}]),
    wxSizer:add(TopRow, ConnBtn, [{flag, ?wxLEFT}, {border, 4}]),
    wxSizer:add(TopRow, RefreshBtn, [{flag, ?wxLEFT}, {border, 4}]),

    %% Left: peer list. Right: history + input row.
    PeerList = wxListBox:new(P, ?wxID_ANY, [{size, {180, -1}}]),
    History = wxTextCtrl:new(P, ?wxID_ANY,
                             [{style, ?wxTE_MULTILINE bor ?wxTE_READONLY
                                      bor ?wxTE_RICH2}]),
    Input = wxTextCtrl:new(P, ?ID_SEND, [{style, ?wxTE_PROCESS_ENTER}]),
    SendBtn = wxButton:new(P, ?ID_SEND, [{label, "Send"}]),
    LeaveBtn = wxButton:new(P, ?ID_LEAVE, [{label, "Leave"}]),
    wxButton:disable(LeaveBtn),
    InputRow = wxBoxSizer:new(?wxHORIZONTAL),
    wxSizer:add(InputRow, Input, [{proportion, 1}]),
    wxSizer:add(InputRow, SendBtn, [{flag, ?wxLEFT}, {border, 4}]),
    wxSizer:add(InputRow, LeaveBtn, [{flag, ?wxLEFT}, {border, 4}]),
    Right = wxBoxSizer:new(?wxVERTICAL),
    wxSizer:add(Right, History, [{proportion, 1}, {flag, ?wxEXPAND}]),
    wxSizer:add(Right, InputRow, [{flag, ?wxEXPAND bor ?wxTOP}, {border, 4}]),
    Body = wxBoxSizer:new(?wxHORIZONTAL),
    wxSizer:add(Body, PeerList, [{flag, ?wxEXPAND}]),
    wxSizer:add(Body, Right, [{proportion, 1},
                              {flag, ?wxEXPAND bor ?wxLEFT}, {border, 6}]),

    Main = wxBoxSizer:new(?wxVERTICAL),
    wxSizer:add(Main, TopRow, [{flag, ?wxEXPAND bor ?wxALL}, {border, 6}]),
    wxSizer:add(Main, Body, [{proportion, 1},
                             {flag, ?wxEXPAND bor ?wxLEFT bor ?wxRIGHT
                                    bor ?wxBOTTOM}, {border, 6}]),
    wxPanel:setSizer(P, Main),
    wxFrame:createStatusBar(F),

    wxFrame:connect(F, close_window),
    wxButton:connect(ConnBtn, command_button_clicked),
    wxButton:connect(RefreshBtn, command_button_clicked),
    wxButton:connect(SendBtn, command_button_clicked),
    wxButton:connect(LeaveBtn, command_button_clicked),
    wxTextCtrl:connect(ConnInput, command_text_enter),
    wxTextCtrl:connect(Input, command_text_enter),
    wxListBox:connect(PeerList, command_listbox_selected),

    wxFrame:show(F),
    S = #state{frame = F, peer_list = PeerList, history = History,
               input = Input, connect_input = ConnInput, leave_btn = LeaveBtn,
               store = chat_store:new()},
    status(S, "Signed in as " ++ Username ++ ". Select a peer to chat."),
    S.

do_connect(#state{connect_input = Ctrl} = S) ->
    {_, Host} = chat_util:split_node(node()),
    case chat_util:parse_peer(wxTextCtrl:getValue(Ctrl), Host) of
        {ok, {room, Room}} ->
            %% Other members arrive later as room_join events.
            ok = chat_server:join(Room),
            wxTextCtrl:clear(Ctrl),
            select({room, Room}, S#state{rooms = (S#state.rooms)#{Room => true}});
        {ok, Node} when Node =:= node() ->
            status(S, "That's you!"),
            S;
        {ok, Node} ->
            %% The result arrives later as peer_up or unreachable.
            ok = chat_server:connect(Node),
            status(S, "Connecting to " ++ atom_to_list(Node)
                      ++ "... it will be listed if it is a chat peer."),
            S;
        {error, bad_room} ->
            status(S, "Room names use only letters, digits, _ and - (at most 32)."),
            S;
        {error, _} ->
            status(S, "Enter a peer like  bob  or  bob@HOSTNAME, or a room like  #general."),
            S
    end.

do_send(#state{selected = undefined} = S) ->
    status(S, "Select a peer or room on the left first."),
    S;
do_send(#state{selected = Conv, input = Input} = S) ->
    case string:trim(wxTextCtrl:getValue(Input)) of
        "" ->
            S;
        Text ->
            Msg = case chat_server:send(Conv, Text) of
                      {ok, M} -> M;
                      {error, offline, M} ->
                          status(S, "Not delivered: that peer is offline."),
                          M;
                      {error, not_member, M} ->
                          status(S, "Not delivered: you left this room. "
                                    "Type its #name above to rejoin."),
                          M
                  end,
            wxTextCtrl:clear(Input),
            append_line(S, Msg),
            S#state{store = chat_store:add_message(Conv, Msg, S#state.store)}
    end.

do_leave(#state{selected = {room, Room}, rooms = Rooms} = S)
  when map_get(Room, Rooms) =:= true ->
    ok = chat_server:leave(Room),
    status(S, "You left #" ++ Room ++ "."),
    S1 = S#state{rooms = (S#state.rooms)#{Room := false}},
    wxButton:disable(S#state.leave_btn),
    refresh_peer_list(S1),
    S1;
do_leave(S) ->
    S.

select(Conv, S) ->
    Store = chat_store:mark_read(Conv, S#state.store),
    S1 = S#state{selected = Conv, store = Store},
    Lines = [chat_store:format_message(M) || M <- chat_store:history(Conv, Store)],
    wxTextCtrl:setValue(S1#state.history, lists:join("\n", Lines)),
    wxTextCtrl:showPosition(S1#state.history,
                            wxTextCtrl:getLastPosition(S1#state.history)),
    wxWindow:setFocus(S1#state.input),
    case Conv of
        {room, Room} ->
            Joined = maps:get(Room, S1#state.rooms, false),
            wxButton:enable(S1#state.leave_btn, [{enable, Joined}]),
            Joined andalso show_members(Room, S1);
        {direct, _} ->
            wxButton:disable(S1#state.leave_btn)
    end,
    refresh_peer_list(S1),
    S1.

show_members(Room, S) ->
    Others = [Name || {_Node, Name} <- chat_server:members(Room)],
    status(S, lists:flatten(["Members of #", Room, ": ",
                             lists:join(", ", ["you" | Others])])).

append_line(#state{history = H}, Msg) ->
    Prefix = case wxTextCtrl:getLastPosition(H) of 0 -> ""; _ -> "\n" end,
    wxTextCtrl:appendText(H, Prefix ++ chat_store:format_message(Msg)).

%% Re-renders the list (rooms first, then peers, each sorted by name) and
%% keeps the selection. Each item carries its conversation key as client
%% data, read back on selection.
refresh_peer_list(#state{peer_list = LB, peers = Peers, rooms = Rooms,
                         store = Store, selected = Selected}) ->
    RoomItems = [{"#" ++ R, {room, R}, Joined} || {R, Joined} <- lists:sort(maps:to_list(Rooms))],
    PeerItems = lists:sort([{Name, {direct, N}, Online}
                            || {N, #{name := Name, online := Online}} <- maps:to_list(Peers)]),
    wxListBox:clear(LB),
    lists:foreach(
      fun({I, {Name, Conv, Active}}) ->
              wxListBox:append(LB, label(Name, Conv, Active, Store), Conv),
              case Conv of
                  Selected -> wxListBox:setSelection(LB, I);
                  _ -> ok
              end
      end,
      lists:enumerate(0, RoomItems ++ PeerItems)).

%% Active is "online" for a peer and "joined" for a room.
label(Name, Conv, Active, Store) ->
    Unread = case chat_store:unread(Conv, Store) of
                 0 -> "";
                 N -> " (" ++ integer_to_list(N) ++ ")"
             end,
    Inactive = case {Active, Conv} of
                   {true, _} -> "";
                   {false, {direct, _}} -> " (offline)";
                   {false, {room, _}} -> " (left)"
               end,
    Name ++ Unread ++ Inactive.

peer_name(Node, #state{peers = Peers}) ->
    case Peers of
        #{Node := #{name := Name}} -> Name;
        _ -> atom_to_list(Node)
    end.

status(#state{frame = F}, Text) ->
    wxFrame:setStatusText(F, Text).
