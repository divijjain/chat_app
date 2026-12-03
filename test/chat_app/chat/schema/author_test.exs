defmodule ChatApp.Chat.Schema.AuthorTest do
  use ExUnit.Case, async: true

  alias ChatApp.Chat.Schema.Author

  describe "the projection" do
    test "reads users, so Chat never imports an Accounts schema" do
      assert Author.__schema__(:source) == "users"
    end

    test "carries an id and a display name, and nothing else" do
      assert Author.__schema__(:fields) == [:id, :name]
    end
  end
end
