defmodule ChatApp.Accounts.Schema.UserTest do
  use ExUnit.Case, async: true

  import ChatApp.DataCase, only: [errors_on: 1]
  import Ecto.Changeset

  alias ChatApp.Accounts.Schema.User

  defp changeset(attrs), do: User.changeset(%User{}, attrs)

  describe "changeset/2 with a valid name" do
    test "casts the name and nothing else" do
      changeset = changeset(%{name: "Divij"})

      assert changeset.valid?
      assert changeset.changes == %{name: "Divij"}
    end

    test "accepts the string keys a submitted form actually sends" do
      changeset = changeset(%{"name" => "Divij"})

      assert changeset.valid?
      assert get_change(changeset, :name) == "Divij"
    end

    test "trims before validating, so padding never reaches the database" do
      assert get_change(changeset(%{name: "  Divij  "}), :name) == "Divij"
    end
  end

  describe "changeset/2 rejects a name it cannot store" do
    test "a missing name" do
      changeset = changeset(%{})

      refute changeset.valid?
      assert "can't be blank" in errors_on(changeset).name
    end

    test "a blank name" do
      assert "can't be blank" in errors_on(changeset(%{name: ""})).name
    end

    test "a whitespace-only name, which trimming turns into a blank one" do
      assert "can't be blank" in errors_on(changeset(%{name: "   "})).name
    end

    test "a name past the 30-character limit" do
      changeset = changeset(%{name: String.duplicate("a", 31)})

      refute changeset.valid?
      assert "should be at most 30 character(s)" in errors_on(changeset).name
    end
  end

  describe "changeset/2 at the length boundary" do
    test "accepts exactly 30 characters" do
      assert changeset(%{name: String.duplicate("a", 30)}).valid?
    end

    test "counts graphemes rather than bytes, so a non-ASCII name is not penalised" do
      name = String.duplicate("é", 30)

      assert byte_size(name) == 60
      assert changeset(%{name: name}).valid?
    end

    test "measures the trimmed name, not the submitted one" do
      padded = "  " <> String.duplicate("a", 30) <> "  "

      assert changeset(%{name: padded}).valid?
    end
  end

  describe "changeset/2 ignores fields a caller must not set" do
    test "an id supplied in params" do
      changeset = changeset(%{name: "Divij", id: 99})

      assert changeset.valid?
      assert get_change(changeset, :id) == nil
    end

    test "timestamps supplied in params" do
      changeset = changeset(%{name: "Divij", inserted_at: ~U[2000-01-01 00:00:00.000000Z]})

      assert changeset.changes == %{name: "Divij"}
    end
  end
end
