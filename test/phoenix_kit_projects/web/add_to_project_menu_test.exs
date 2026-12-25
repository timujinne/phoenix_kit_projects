defmodule PhoenixKitProjects.Web.AddToProjectMenuTest do
  @moduledoc """
  "Add to project…" stands twice on the page: a menu of its own beside "Add
  task", and on a phone its entries in the one "+" menu. Both offer the same,
  and only what the viewer may do there.
  """

  use PhoenixKitProjects.LiveCase, async: false

  import PhoenixKitProjects.AssigneeFixtures

  alias PhoenixKitProjects.{Extensions, Features, Members, Projects}

  setup do
    PhoenixKitProjects.Extensions.Registry.refresh()
    project = fixture_project()
    {:ok, _} = Extensions.enable(project, "events")
    {:ok, _} = Features.set_flags(project, %{"project_time" => true, "assignee_access" => true})
    {:ok, project: Projects.get_project(project.uuid)}
  end

  defp open(conn, project) do
    {:ok, lv, _html} = live(conn, "/en/admin/projects/#{project.uuid}")
    lv
  end

  defp menus(project),
    do: ["#project-add-menu-#{project.uuid}", "#project-add-menu-phone-#{project.uuid}"]

  # What a menu offers, of the three things a project takes besides a task.
  defp offered(lv, menu) do
    for {name, selector} <- [
          subproject: "[phx-value-session*='subproject']",
          event: "[phx-click=add_via_tab]",
          time: "[phx-click=open_log_time]"
        ],
        has_element?(lv, "#{menu} #{selector}"),
        do: name
  end

  defp member(conn, project, role) do
    user!("first")
    user = user!("member")
    {:ok, _} = Members.add_member(project, user.uuid, role: role)
    put_test_scope(conn, worker_scope(user))
  end

  test "an administrator is offered all three, in both menus", %{conn: conn, project: project} do
    lv = conn |> put_test_scope(fake_scope()) |> open(project)

    for menu <- menus(project),
        do: assert({menu, offered(lv, menu)} == {menu, [:subproject, :event, :time]})
  end

  test "the phone's menu opens the Events tab with its form", %{conn: conn, project: project} do
    lv = conn |> put_test_scope(fake_scope()) |> open(project)

    html =
      lv
      |> element("#project-add-menu-phone-#{project.uuid} [phx-click=add_via_tab]")
      |> render_click()

    assert html =~ "new-event-form-#{project.uuid}"
  end

  describe "who may not add tasks" do
    setup %{project: project} do
      {:ok, project} =
        Projects.update_project(project, %{
          "settings" => Map.put(project.settings, "authz", %{"create_tasks" => "managers"})
        })

      {:ok, project: project}
    end

    test "is offered neither a sub-project nor an event", %{conn: conn, project: project} do
      lv = conn |> member(project, "member") |> open(project)
      for menu <- menus(project), do: assert({menu, offered(lv, menu)} == {menu, [:time]})
    end

    test "cannot open the event form by hand", %{conn: conn, project: project} do
      lv = conn |> member(project, "member") |> open(project)
      html = render_click(lv, "add_via_tab", %{"tab" => "ext:events:events"})
      refute html =~ "new-event-form-#{project.uuid}"
    end

    test "a manager is offered all three", %{conn: conn, project: project} do
      lv = conn |> member(project, "manager") |> open(project)

      for menu <- menus(project),
          do: assert({menu, offered(lv, menu)} == {menu, [:subproject, :event, :time]})
    end
  end

  # Its tasks are read-only; time may still be written down afterwards.
  test "an archived project takes time and nothing else", %{conn: conn, project: project} do
    {:ok, project} = Projects.archive_project(project)
    lv = conn |> put_test_scope(fake_scope()) |> open(project)

    for menu <- menus(project), do: assert({menu, offered(lv, menu)} == {menu, [:time]})

    html = render_click(lv, "add_via_tab", %{"tab" => "ext:events:events"})
    refute html =~ "new-event-form-#{project.uuid}"
  end

  test "with nothing to offer there is no menu", %{conn: conn, project: project} do
    {:ok, _} = Features.set_flags(project, %{"project_time" => false})
    {:ok, project} = project.uuid |> Projects.get_project() |> Projects.archive_project()
    lv = conn |> put_test_scope(fake_scope()) |> open(project)

    for menu <- menus(project), do: refute(has_element?(lv, menu))
  end
end
