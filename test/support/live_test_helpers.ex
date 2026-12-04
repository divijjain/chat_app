defmodule ChatAppWeb.LiveTestHelpers do
  @moduledoc """
  Helpers for tests that drive LiveViews, and presence across process boundaries.

  `await_element/4` exists because a LiveView test observes a *third* process:
  PubSub delivers a broadcast to subscribers one send at a time, so the test
  receiving its own copy proves nothing about the view having handled its own.
  """

  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias ChatApp.Presence

  @doc "Puts a user into the connection's session, as the join flow would."
  def join_as(conn, user), do: Plug.Test.init_test_session(conn, %{"user_id" => user.id})

  @doc "Tracks a user from a process of its own, standing in for one open tab."
  def open_tab(user) do
    test = self()

    pid =
      spawn(fn ->
        {:ok, _ref} = Presence.track_user(user)
        send(test, {:tracked, self()})

        receive do
          :close -> :ok
        end
      end)

    assert_receive {:tracked, ^pid}
    pid
  end

  @doc "Tracks a user as present in one room, from a process of its own."
  def open_room_tab(room_id, user) do
    test = self()

    pid =
      spawn(fn ->
        {:ok, _ref} = Presence.track_room(room_id, user)
        send(test, {:tracked, self()})

        receive do
          :close -> :ok
        end
      end)

    assert_receive {:tracked, ^pid}
    pid
  end

  @doc "Closes a tab and waits for the process to be gone before returning."
  def close_tab(pid) do
    ref = Process.monitor(pid)
    send(pid, :close)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  end

  @doc "Stops a LiveView the way a closed browser tab would, and waits for it."
  def close_view(view) do
    ref = Process.monitor(view.pid)
    GenServer.stop(view.pid, :normal)
    assert_receive {:DOWN, ^ref, :process, _pid, _reason}
  end

  @doc "Asserts an element turns up, retrying while the view catches up."
  def await_element(view, selector, text \\ nil, tries \\ 50)

  def await_element(view, selector, text, 0) do
    assert has_element?(view, selector, text)
  end

  def await_element(view, selector, text, tries) do
    if has_element?(view, selector, text) do
      assert has_element?(view, selector, text)
    else
      Process.sleep(5)
      await_element(view, selector, text, tries - 1)
    end
  end

  @doc "Asserts an element goes away, retrying while the view catches up."
  def await_no_element(view, selector, tries \\ 50)

  def await_no_element(view, selector, 0), do: refute(has_element?(view, selector))

  def await_no_element(view, selector, tries) do
    if has_element?(view, selector) do
      Process.sleep(5)
      await_no_element(view, selector, tries - 1)
    else
      refute has_element?(view, selector)
    end
  end

  @doc "Builds a second, independent browser session already joined as the given user."
  def session_for(user), do: build_conn() |> join_as(user)
end
