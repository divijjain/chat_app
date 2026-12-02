defmodule ChatApp.AccountsTest do
  use ChatApp.DataCase, async: true

  import ChatApp.AccountsFixtures

  alias ChatApp.Accounts
  alias ChatApp.Accounts.Repository

  describe "create_user/1" do
    test "inserts a user with a valid name" do
      assert {:ok, user} = Repository.create_user(%{name: "Divij"})
      assert user.name == "Divij"
      assert user.id
    end

    test "trims surrounding whitespace" do
      assert {:ok, user} = Repository.create_user(%{name: "  Divij  "})
      assert user.name == "Divij"
    end

    test "keeps microsecond precision on timestamps" do
      assert {:ok, user} = Repository.create_user(%{name: "Divij"})
      assert user.inserted_at.microsecond != {0, 0}
    end

    test "rejects a missing name" do
      assert {:error, changeset} = Repository.create_user(%{})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "rejects a blank name" do
      assert {:error, changeset} = Repository.create_user(%{name: ""})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "rejects a whitespace-only name" do
      assert {:error, changeset} = Repository.create_user(%{name: "   "})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "accepts a name of exactly 30 characters" do
      name = String.duplicate("a", 30)
      assert {:ok, user} = Repository.create_user(%{name: name})
      assert user.name == name
    end

    test "rejects a name longer than 30 characters" do
      assert {:error, changeset} = Repository.create_user(%{name: String.duplicate("a", 31)})
      assert "should be at most 30 character(s)" in errors_on(changeset).name
    end

    test "rejects a duplicate name" do
      user_fixture(name: "Divij")

      assert {:error, changeset} = Repository.create_user(%{name: "Divij"})
      assert "has already been taken" in errors_on(changeset).name
    end

    test "rejects a name differing only by case" do
      user_fixture(name: "Divij")

      assert {:error, changeset} = Repository.create_user(%{name: "divij"})
      assert "has already been taken" in errors_on(changeset).name

      assert {:error, changeset} = Repository.create_user(%{name: "DIVIJ"})
      assert "has already been taken" in errors_on(changeset).name
    end

    test "returns a changeset error rather than raising on a duplicate" do
      user_fixture(name: "Divij")

      assert {:error, %Ecto.Changeset{}} = Repository.create_user(%{name: "divij"})
    end
  end

  describe "list_users/1" do
    test "returns an empty list when there are no users" do
      assert Accounts.list_users() == []
    end

    test "returns every user" do
      alice = user_fixture(name: "alice")
      bob = user_fixture(name: "bob")

      assert Enum.map(Accounts.list_users(), & &1.id) == [alice.id, bob.id]
    end

    test "orders by name so truncation is deterministic" do
      user_fixture(name: "carol")
      user_fixture(name: "alice")
      user_fixture(name: "bob")

      assert Enum.map(Accounts.list_users(), & &1.name) == ["alice", "bob", "carol"]
    end

    test "respects an explicit limit" do
      user_fixture(name: "alice")
      user_fixture(name: "bob")
      user_fixture(name: "carol")

      assert Enum.map(Accounts.list_users(limit: 2), & &1.name) == ["alice", "bob"]
    end
  end

  describe "get_user/1" do
    test "returns the user for a known id" do
      user = user_fixture()

      assert {:ok, found} = Accounts.get_user(user.id)
      assert found.id == user.id
    end

    test "returns :not_found for an unknown id" do
      assert Accounts.get_user(-1) == {:error, :not_found}
    end
  end

  describe "find_or_create_user/1" do
    test "creates a user that does not exist yet" do
      assert {:ok, user} = Accounts.find_or_create_user("Divij")
      assert user.name == "Divij"
      assert Enum.map(Accounts.list_users(), & &1.id) == [user.id]
    end

    test "returns the existing user instead of creating a second" do
      {:ok, first} = Accounts.find_or_create_user("Divij")
      {:ok, second} = Accounts.find_or_create_user("Divij")

      assert second.id == first.id
      assert length(Accounts.list_users()) == 1
    end

    test "matches an existing user regardless of case" do
      {:ok, original} = Accounts.find_or_create_user("Divij")

      for spelling <- ["divij", "DIVIJ", "dIvIj"] do
        assert {:ok, user} = Accounts.find_or_create_user(spelling)
        assert user.id == original.id
        assert user.name == "Divij"
      end

      assert length(Accounts.list_users()) == 1
    end

    test "trims the submitted name" do
      assert {:ok, user} = Accounts.find_or_create_user("  Divij  ")
      assert user.name == "Divij"
    end

    test "matches an existing user after trimming" do
      {:ok, original} = Accounts.find_or_create_user("Divij")

      assert {:ok, user} = Accounts.find_or_create_user("   divij   ")
      assert user.id == original.id
    end

    test "rejects a blank name" do
      assert {:error, changeset} = Accounts.find_or_create_user("")
      assert "can't be blank" in errors_on(changeset).name
      assert Accounts.list_users() == []
    end

    test "rejects a whitespace-only name" do
      assert {:error, changeset} = Accounts.find_or_create_user("     ")
      assert "can't be blank" in errors_on(changeset).name
      assert Accounts.list_users() == []
    end

    test "rejects a name longer than 30 characters" do
      assert {:error, changeset} = Accounts.find_or_create_user(String.duplicate("a", 31))
      assert "should be at most 30 character(s)" in errors_on(changeset).name
      assert Accounts.list_users() == []
    end

    test "raises on a non-binary name" do
      assert_raise FunctionClauseError, fn -> Accounts.find_or_create_user(nil) end
    end
  end

  describe "find_or_create_user/1 under concurrency" do
    test "twenty simultaneous joins of the same name yield one user" do
      results =
        1..20
        |> Task.async_stream(fn _ -> Accounts.find_or_create_user("Divij") end,
          max_concurrency: 20,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.all?(results, &match?({:ok, _}, &1)),
             "every caller must get a user, not a constraint error"

      ids = results |> Enum.map(fn {:ok, user} -> user.id end) |> Enum.uniq()
      assert length(ids) == 1, "all callers must receive the same user"

      assert [user] = Accounts.list_users()
      assert user.name == "Divij"
    end
  end

  describe "get_user_by_name/1" do
    test "finds a user by exact name" do
      user = user_fixture(name: "Divij")

      assert {:ok, found} = Repository.get_user_by_name("Divij")
      assert found.id == user.id
    end

    test "finds a user regardless of case" do
      user = user_fixture(name: "Divij")

      for spelling <- ["divij", "DIVIJ", "dIvIj"] do
        assert {:ok, found} = Repository.get_user_by_name(spelling)
        assert found.id == user.id
      end
    end

    test "returns :not_found when nobody matches" do
      user_fixture(name: "Divij")

      assert Repository.get_user_by_name("Somebody Else") == {:error, :not_found}
    end
  end
end
