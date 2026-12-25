defmodule PhoenixKitProjects.ResourceLinksAssigneeTest do
  @moduledoc """
  Under `assignee_access` someone who is in a tree only through a task may
  open all of it, so a mention of its records is no locked chip to them, and
  a short ref they type becomes a link. Nothing outside the tree opens.
  """

  use PhoenixKitProjects.DataCase, async: false

  import PhoenixKitProjects.AssigneeFixtures

  alias PhoenixKitProjects.{Projects, RefText, ResourceLinks}
  alias PhoenixKitProjects.Schemas.Assignment
  alias PhoenixKitProjects.Test.Repo

  defp visible(ctx, uuids),
    do: ResourceLinks.visible_resource_uuids(uuids, scope: worker_scope(ctx.user))

  for kind <- [:person, :team, :department] do
    test "a #{kind}'s task opens the records of its tree, and of nothing else" do
      ctx = tree!(unquote(kind))
      inside = [ctx.route.uuid, ctx.block.uuid, ctx.root_task.uuid, ctx.others.uuid]
      outside = [ctx.top.uuid, ctx.sibling.uuid]

      assert Enum.sort(visible(ctx, inside ++ outside)) == Enum.sort(inside)
    end
  end

  test "with the flag off nothing opens" do
    ctx = tree!(:person, flag: :none)
    # Being put on a task there gives a seat in the block, and only in it.
    assert visible(ctx, [ctx.route.uuid, ctx.root_task.uuid]) == []
  end

  test "a deactivated account sees nothing" do
    ctx = tree!(:person)
    ctx.user |> Ecto.Changeset.change(is_active: false) |> Repo.update!()

    assert ResourceLinks.visible_resource_uuids([ctx.others.uuid], user_uuid: ctx.user.uuid) == []
  end

  test "a short ref they type becomes the task's mention" do
    ctx = tree!(:person)
    RefText.put_writer({:scope, worker_scope(ctx.user)})
    ref = Assignment.ref(Projects.get_assignment(ctx.others.uuid))

    assert RefText.expand("See ##{ref}") == "See #[project_task:#{ctx.others.uuid}|#{ref}]"
  end
end
