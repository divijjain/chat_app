defmodule ChatApp.Repo.Migrations.CreateUsers do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :name, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    # Case-insensitive uniqueness without the citext extension, so this
    # migration runs on any Postgres. "Divij" and "divij" are the same person;
    # the first spelling submitted is kept for display.
    create unique_index(:users, ["lower(name)"], name: :users_lower_name_index)
  end
end
