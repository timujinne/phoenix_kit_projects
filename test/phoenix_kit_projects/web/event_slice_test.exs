defmodule PhoenixKitProjects.Web.EventSliceTest do
  @moduledoc """
  The events slice (the panel's list, 2026-10-05): an event can be called off
  and put back on; an event that took place offers "Log what happened" (time
  on the project, linked to the event); the hub's "Add to project…" menu opens
  the Events tab with its form; the project's own Log time takes a day.
  """

  use PhoenixKitProjects.LiveCase, async: false

  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Users.Auth
  alias PhoenixKitProjects.{Extensions, Features, Ledger, ProjectEvents, Projects}
  alias PhoenixKitProjects.Schemas.ProjectEvent
  alias PhoenixKitProjects.Test.{Access, Repo}
  alias PhoenixKitProjects.Web.ProjectEventsLive

  setup %{conn: conn} do
    PhoenixKitProjects.Extensions.Registry.refresh()
    project = fixture_project()
    {:ok, _} = Extensions.enable(project, "events")
    {:ok, conn: put_test_scope(conn, fake_scope()), project: project}
  end

  defp user! do
    {:ok, user} =
      Auth.register_user(%{
        email: "slice-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    Access.grant_projects!(user)
    user
  end

  defp mount_tab(conn, project, user, extra \\ %{}) do
    live_isolated(conn, ProjectEventsLive,
      session:
        Map.merge(
          %{
            "project_uuid" => project.uuid,
            "ext_key" => "events",
            "instance_key" => "default",
            "config" => %{},
            "current_user_uuid" => user.uuid,
            "can_write" => true,
            "locale" => "en"
          },
          extra
        )
    )
  end

  defp past_meeting!(project) do
    start = DateTime.utc_now() |> DateTime.add(-3 * 3600) |> DateTime.truncate(:second)

    {:ok, event} =
      ProjectEvents.create(project, %{
        title: "Client meeting",
        all_day: false,
        starts_at: start,
        ends_at: DateTime.add(start, 90 * 60)
      })

    event
  end

  defp logged?(action, actor_uuid) do
    import Ecto.Query

    Repo.exists?(
      from(e in Entry,
        where: e.action == ^action and e.actor_uuid == ^actor_uuid
      )
    )
  end

  describe "called off" do
    test "cancel keeps the row, marks it, logs it; restore puts it back", %{project: project} do
      event = past_meeting!(project)

      actor = Ecto.UUID.generate()
      assert {:ok, cancelled} = ProjectEvents.cancel(event, actor_uuid: actor)
      assert ProjectEvent.cancelled?(cancelled)
      assert logged?("projects.event_cancelled", actor)
      assert ProjectEvents.get(project.uuid, event.uuid).cancelled_at
      # Twice is still once.
      assert {:ok, ^cancelled} = ProjectEvents.cancel(cancelled)

      assert ProjectEvents.list_for_project(project.uuid, cancelled: false) == []
      assert [_] = ProjectEvents.list_for_project(project.uuid)

      assert {:ok, back} = ProjectEvents.restore(cancelled, actor_uuid: actor)
      refute ProjectEvent.cancelled?(back)
      assert logged?("projects.event_restored", actor)
      assert [_] = ProjectEvents.list_for_project(project.uuid, cancelled: false)
    end

    test "the tab calls an event off and back on; a called-off one leaves Upcoming",
         %{conn: conn, project: project} do
      {:ok, event} =
        ProjectEvents.create(project, %{
          title: "Site visit",
          starts_at: DateTime.add(DateTime.utc_now(), 86_400, :second)
        })

      {:ok, view, _html} = mount_tab(conn, project, user!())
      render_click(view, "select_event", %{"uuid" => event.uuid})
      html = render_click(view, "cancel_event", %{"uuid" => event.uuid})

      assert html =~ "Event called off."
      assert html =~ "✕ Site visit"
      assert ProjectEvents.get(project.uuid, event.uuid).cancelled_at
      refute view |> element("button[phx-click=select_event]", "Site visit") |> has_element?()

      html = render_click(view, "restore_event", %{"uuid" => event.uuid})
      assert html =~ "Event is back on."
      refute ProjectEvents.get(project.uuid, event.uuid).cancelled_at
    end

    test "a reader cannot call an event off", %{conn: conn, project: project} do
      event = past_meeting!(project)
      {:ok, view, _} = mount_tab(conn, project, user!(), %{"can_write" => false})
      render_click(view, "cancel_event", %{"uuid" => event.uuid})
      refute ProjectEvents.get(project.uuid, event.uuid).cancelled_at
    end
  end

  describe "log what happened" do
    setup %{project: project} do
      {:ok, _} = Features.set_flags(project, %{"project_time" => true})
      :ok
    end

    test "a past event offers it, prefilled; the entry is linked to the event",
         %{conn: conn, project: project} do
      event = past_meeting!(project)
      user = user!()
      {:ok, view, _} = mount_tab(conn, project, user)

      html = render_click(view, "select_event", %{"uuid" => event.uuid})
      assert html =~ "Log what happened"

      html = render_click(view, "open_event_log", %{})
      assert html =~ ~s(value="Client meeting")
      # The event's own length, 90 minutes.
      assert html =~ ~s(value="90") or html =~ ~s(value="1.5")

      html =
        view
        |> form("#event-log-form-#{event.uuid}", %{
          "duration" => %{"amount" => "45", "unit" => "minutes"},
          "note" => "Went well"
        })
        |> render_submit()

      assert html =~ "Time logged."

      assert [entry] = Ledger.list_entries(project.uuid, metadata: %{"event_uuid" => event.uuid})
      assert Decimal.equal?(entry.amount, 45)
      assert entry.actor_uuid == user.uuid
      assert DateTime.compare(entry.started_at, event.starts_at) == :eq
      # The detail lists what was logged on it.
      assert html =~ "Went well"
    end

    test "not for an event still to come, nor for one called off", %{conn: conn, project: project} do
      {:ok, future} =
        ProjectEvents.create(project, %{
          title: "Later",
          all_day: false,
          starts_at: DateTime.add(DateTime.utc_now(), 7200, :second)
        })

      past = past_meeting!(project)
      {:ok, _} = ProjectEvents.cancel(past)
      {:ok, view, _} = mount_tab(conn, project, user!())

      refute render_click(view, "select_event", %{"uuid" => future.uuid}) =~ "Log what happened"
      refute render_click(view, "select_event", %{"uuid" => past.uuid}) =~ "Log what happened"

      render_click(view, "log_event_time", %{
        "uuid" => past.uuid,
        "duration" => %{"amount" => "30", "unit" => "minutes"}
      })

      assert Ledger.list_entries(project.uuid, metadata: %{"event_uuid" => past.uuid}) == []
    end

    test "not while the project keeps no time on itself", %{conn: conn, project: project} do
      {:ok, _} = Features.set_flags(project, %{"project_time" => false})
      event = past_meeting!(project)
      {:ok, view, _} = mount_tab(conn, project, user!())
      refute render_click(view, "select_event", %{"uuid" => event.uuid}) =~ "Log what happened"
    end
  end

  test "an \"add\" intent mounts the tab with the new-event form open",
       %{conn: conn, project: project} do
    {:ok, _view, html} = mount_tab(conn, project, user!(), %{"intent" => "add"})
    assert html =~ "new-event-form-#{project.uuid}"

    {:ok, _view, html} =
      mount_tab(conn, project, user!(), %{"intent" => "add", "can_write" => false})

    refute html =~ "new-event-form-#{project.uuid}"
  end

  describe "a project archived or restored under an open tab" do
    defp new_event?(view), do: has_element?(view, "[phx-click=open_new_event]")

    test "the buttons go and come back", %{conn: conn, project: project} do
      {:ok, view, _html} = mount_tab(conn, project, user!())
      assert new_event?(view)

      {:ok, archived} = Projects.archive_project(project)
      refute new_event?(view)

      {:ok, _} = Projects.unarchive_project(archived)
      assert new_event?(view)
    end

    test "opened on an archived project, it follows the restoring", %{
      conn: conn,
      project: project
    } do
      {:ok, archived} = Projects.archive_project(project)
      page = %{"can_write" => false, "can_write_restored" => true}
      {:ok, view, _html} = mount_tab(conn, archived, user!(), page)
      refute new_event?(view)

      {:ok, _} = Projects.unarchive_project(archived)
      assert new_event?(view)
    end

    # The page answers by the role the viewer acts under, the tab only by the
    # account, which may hold a stronger one.
    test "who acts under a narrower role than they hold gains nothing by the restoring",
         %{conn: conn, project: project} do
      {:ok, project} =
        Projects.update_project(project, %{
          "settings" => Map.put(project.settings, "authz", %{"create_tasks" => "managers"})
        })

      {:ok, archived} = Projects.archive_project(project)
      user!()
      strong = user!()
      member = PhoenixKitProjects.AssigneeFixtures.user!("manager")

      for {user, role, expected} <- [{strong, "viewer", false}, {member, "manager", true}] do
        {:ok, _} = PhoenixKitProjects.Members.add_member(archived, user.uuid, role: role)
        scope = PhoenixKitProjects.AssigneeFixtures.worker_scope(user)

        {:ok, page, _html} =
          conn |> put_test_scope(scope) |> live("/en/admin/projects/#{archived.uuid}/events")

        tab = Enum.find(live_children(page), &(&1.module == ProjectEventsLive))
        refute new_event?(tab)

        {:ok, _} = Projects.unarchive_project(Projects.get_project(archived.uuid))
        assert {role, new_event?(tab)} == {role, expected}
        {:ok, _} = Projects.archive_project(Projects.get_project(archived.uuid))
      end
    end

    test "restoring gives nothing to who had no right, nor to nobody",
         %{conn: conn, project: project} do
      {:ok, project} =
        Projects.update_project(project, %{
          "settings" => Map.put(project.settings, "authz", %{"create_tasks" => "managers"})
        })

      {:ok, archived} = Projects.archive_project(project)
      # The first account of a site is its Owner, who may do anything.
      user!()
      reader = PhoenixKitProjects.AssigneeFixtures.user!("reader")
      {:ok, _} = PhoenixKitProjects.Members.add_member(archived, reader.uuid, role: "viewer")
      {:ok, view, _html} = mount_tab(conn, archived, reader, %{"can_write" => false})

      {:ok, nobodys, _html} =
        mount_tab(conn, archived, reader, %{
          "can_write" => false,
          "can_write_restored" => true,
          "current_user_uuid" => nil
        })

      {:ok, _} = Projects.unarchive_project(archived)
      refute new_event?(view)
      refute new_event?(nobodys)
    end

    test "a tab the page handed no right stays without on a live project",
         %{conn: conn, project: project} do
      {:ok, view, _html} = mount_tab(conn, project, user!(), %{"can_write" => false})
      {:ok, archived} = Projects.archive_project(project)
      {:ok, _} = Projects.unarchive_project(archived)
      refute new_event?(view)
    end
  end

  describe "the project page" do
    test "\"Add to project…\" offers an event and opens the Events tab with its form",
         %{conn: conn, project: project} do
      {:ok, view, html} = live(conn, "/en/admin/projects/#{project.uuid}")
      assert html =~ "Add to project…"

      html =
        view
        |> element(~s(#project-add-menu-#{project.uuid} button[phx-click="add_via_tab"]))
        |> render_click()

      assert html =~ "new-event-form-#{project.uuid}"
    end

    test "a forged pick of a tab that offers no add does nothing", %{conn: conn, project: project} do
      {:ok, view, _} = live(conn, "/en/admin/projects/#{project.uuid}")
      html = render_click(view, "add_via_tab", %{"tab" => "ext:nope:nope"})
      refute html =~ "new-event-form-#{project.uuid}"
    end

    test "Log time takes the day the work was done, never a later one",
         %{conn: conn, project: project} do
      {:ok, _} = Features.set_flags(project, %{"project_time" => true})
      project = Projects.get_project(project.uuid)
      {:ok, view, _} = live(conn, "/en/admin/projects/#{project.uuid}")

      render_click(view, "open_log_time", %{})
      yesterday = Date.add(Date.utc_today(), -1)

      view
      |> form("#work-entry-form-#{project.uuid}", %{
        "duration" => %{"amount" => "20", "unit" => "minutes"},
        "date" => Date.to_iso8601(yesterday)
      })
      |> render_submit()

      assert [entry] = Ledger.list_entries(project.uuid)
      assert DateTime.to_date(entry.ended_at) == yesterday

      render_click(view, "open_log_time", %{})

      html =
        view
        |> form("#work-entry-form-#{project.uuid}", %{
          "duration" => %{"amount" => "20", "unit" => "minutes"},
          "date" => Date.to_iso8601(Date.add(Date.utc_today(), 2))
        })
        |> render_submit()

      assert html =~ "The day cannot be in the future."
      assert length(Ledger.list_entries(project.uuid)) == 1
    end
  end
end
