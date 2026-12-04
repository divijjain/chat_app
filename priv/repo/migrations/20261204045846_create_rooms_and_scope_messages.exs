defmodule ChatApp.Repo.Migrations.CreateRoomsAndScopeMessages do
  use Ecto.Migration

  @default_room "general"

  # Explicit up/down rather than change/0: the backfill needs flush/0 between
  # DDL and data, and flush/0 is not supported inside change/0 on rollback.
  def up do
    create table(:rooms) do
      add :name, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:rooms, ["lower(name)"], name: :rooms_lower_name_index)

    flush()

    execute(
      "INSERT INTO rooms (name, inserted_at, updated_at) VALUES ('#{@default_room}', now(), now())"
    )

    alter table(:messages) do
      add :room_id, references(:rooms, on_delete: :restrict)
    end

    flush()

    execute(
      "UPDATE messages SET room_id = (SELECT id FROM rooms WHERE name = '#{@default_room}')"
    )

    execute("ALTER TABLE messages ALTER COLUMN room_id SET NOT NULL")

    # The recent-messages query is now per room; without room_id leading, it
    # scans every room's history to find one room's last 50.
    drop_if_exists index(:messages, [:inserted_at, :id])
    create index(:messages, [:room_id, :inserted_at, :id])
  end

  def down do
    drop index(:messages, [:room_id, :inserted_at, :id])
    create index(:messages, [:inserted_at, :id])

    alter table(:messages) do
      remove :room_id
    end

    drop table(:rooms)
  end
end
