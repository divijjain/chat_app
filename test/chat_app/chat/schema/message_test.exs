defmodule ChatApp.Chat.Schema.MessageTest do
  use ExUnit.Case, async: true

  import ChatApp.DataCase, only: [errors_on: 1]
  import Ecto.Changeset

  alias ChatApp.Chat.Schema.Message

  defp changeset(attrs, message \\ %Message{}), do: Message.changeset(message, attrs)

  describe "changeset/2 with a valid body" do
    test "casts the body and nothing else" do
      changeset = changeset(%{body: "hello room"})

      assert changeset.valid?
      assert changeset.changes == %{body: "hello room"}
    end

    test "accepts the string keys the composer actually sends" do
      changeset = changeset(%{"body" => "hello room"})

      assert changeset.valid?
      assert get_change(changeset, :body) == "hello room"
    end

    test "trims surrounding whitespace" do
      assert get_change(changeset(%{body: "\n  hello room  \n"}), :body) == "hello room"
    end

    test "keeps whitespace inside the body, which carries meaning" do
      assert get_change(changeset(%{body: "line one\n\nline two"}), :body) ==
               "line one\n\nline two"
    end
  end

  describe "changeset/2 rejects a body it cannot store" do
    test "a missing body" do
      changeset = changeset(%{})

      refute changeset.valid?
      assert "can't be blank" in errors_on(changeset).body
    end

    test "a blank body" do
      assert "can't be blank" in errors_on(changeset(%{body: ""})).body
    end

    test "a whitespace-only body, so the composer cannot post an empty bubble" do
      assert "can't be blank" in errors_on(changeset(%{body: "   \n  "})).body
    end

    test "a body past the 2000-character limit" do
      changeset = changeset(%{body: String.duplicate("a", 2001)})

      refute changeset.valid?
      assert "should be at most 2000 character(s)" in errors_on(changeset).body
    end
  end

  describe "changeset/2 at the length boundary" do
    test "accepts exactly 2000 characters" do
      assert changeset(%{body: String.duplicate("a", 2000)}).valid?
    end

    test "counts graphemes rather than bytes, so an emoji body is not penalised" do
      body = String.duplicate("🙂", 2000)

      assert byte_size(body) == 8000
      assert changeset(%{body: body}).valid?
    end
  end

  describe "changeset/2 and the author" do
    test "never casts user_id, however it is spelled in params" do
      for attrs <- [%{body: "hi", user_id: 99}, %{"body" => "hi", "user_id" => 99}] do
        changeset = changeset(attrs)

        assert changeset.changes == %{body: "hi"}
        assert get_change(changeset, :user_id) == nil
      end
    end

    test "leaves a user_id set on the struct alone, since that is the only way in" do
      changeset = changeset(%{body: "hi", user_id: 99}, %Message{user_id: 7})

      assert get_field(changeset, :user_id) == 7
    end

    test "does not cast the author association either" do
      changeset = changeset(%{body: "hi", author: %{name: "impostor"}})

      assert changeset.changes == %{body: "hi"}
    end
  end
end
