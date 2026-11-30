require "test_helper"

class User::WrappedTest < ActiveSupport::TestCase
  setup do
    @user = create_user(slack_id: "U_WRAPPED", display_name: "wrapped_builder")
    @wrapped = User::Wrapped.new(@user)
  end

  test "shows only the core slides when there is nothing optional to show" do
    assert_equal %w[intro earned spent devlogs devlog_breakdown streaks projects votes reports achievements missions shop finale], @wrapped.slides
  end

  test "sums earnings by category, spending, and the biggest haul" do
    attendance = ShowAndTellAttendance.create!(user: @user, date: Date.current)
    @user.ledger_entries.create!(amount: 400, reason: "Grant", ledgerable: @user)
    @user.ledger_entries.create!(amount: 75, reason: "Show and tell", ledgerable: attendance)
    @user.ledger_entries.create!(amount: -60, reason: "Adjustment", ledgerable: @user)

    assert_equal [ "manual", "show_and_tell" ], @wrapped.categories.map { |category| category[:key] }
    assert_equal [ 475, 60, 415 ], [ @wrapped.total_earned, @wrapped.total_spent, @wrapped.balance ]
    assert_equal 400, @wrapped.biggest_haul.amount
  end

  test "credits ship payouts and virality to shipped projects" do
    project = create_project("Nebula", shipped_at: Time.current, duration_seconds: 2.hours.to_i, marked_fire_at: Time.current)
    ship_event = Post::ShipEvent.create!(body: "Shipped!", uploading_attachments: true, multiplier: 2.5)
    project.posts.create!(user: @user, postable: ship_event)
    @user.ledger_entries.create!(amount: 300, reason: "Ship payout", ledgerable: ship_event)
    @user.ledger_entries.create!(amount: 100, reason: "Virality", ledgerable: project)
    create_project("Draft")

    entry = @wrapped.shipped_projects.sole
    assert_equal [ project, 300, 100, 400, 2.5, 200.0 ], entry.values_at(:project, :stardust, :virality, :total_stardust, :multiplier, :stardust_per_hour)
    assert_equal entry, @wrapped.best_project
    assert_equal entry, @wrapped.efficiency_project
    assert_equal [ project ], @wrapped.super_stars
    assert_equal [ { project: project, virality: 100 } ], @wrapped.virality_projects
  end

  test "counts devlogs per project and finds the project with the most time" do
    first = create_project("First")
    second = create_project("Second")
    [ [ first, 1.hour ], [ first, 2.hours ], [ second, 4.hours ] ].each do |project, duration|
      project.posts.create!(user: @user, postable: Post::Devlog.create!(body: "Progress", duration_seconds: duration.to_i, uploading_attachments: true))
    end

    assert_equal [ 3, 7.0 ], [ @wrapped.total_devlogs, @wrapped.total_devlog_hours ]
    assert_equal [ first, second ], @wrapped.devlog_projects.map { |entry| entry[:project] }
    assert_equal second, @wrapped.most_time_project[:project]
  end

  test "builds the activity graph and sticky streak stats" do
    start = StreakActivity::CALENDAR_FIRST_MONTH
    StickyStreak.create!(user: @user, kind: "first", started_on: start)
    [ 300, 3600, 120 ].each_with_index { |seconds, day| StreakActivity.create!(user: @user, activity_date: start + day, coded_seconds: seconds) }
    levels = @wrapped.activity_graph[:days].to_h { |day| [ day[:date], day[:level] ] }

    assert_equal [ 3, 4020 ], @wrapped.activity_graph.values_at(:active_days, :total_seconds)
    assert_equal [ 2, 3, 1 ], levels.values_at(start, start + 1, start + 2)
    assert_equal [ 2, 0 ], [ @wrapped.sticky_days, @wrapped.claimed_stickers ]
  end

  test "ranks opted-in users on the leaderboard" do
    assert_nil @wrapped.leaderboard[:rank]

    leader = create_user(slack_id: "U_LEADER", display_name: "leader")
    [ [ @user, 100 ], [ leader, 300 ] ].each do |user, earned|
      user.update!(approx_total_earned: earned)
      (user.preference || user.build_preference).update!(leaderboard_optin: true)
    end
    leaderboard = User::Wrapped.new(@user).leaderboard

    assert_equal [ 2, 2 ], leaderboard.values_at(:rank, :total)
    assert_equal %w[leader wrapped_builder], leaderboard[:top_users].map(&:second)
  end

  test "lists achievements and completed missions" do
    @user.award_achievement!(:certificate_earned)
    mission = create_mission
    mission.update!(achievement_name: "Stargazer")
    @user.achievements.create!(achievement_slug: mission.achievement_slug, earned_at: 1.day.ago)
    ship_to_mission!(create_project("Mission ship"), @user, mission, status: "approved")

    assert_equal [ "Certified Stardancer", "Stargazer" ], @wrapped.achievements.map { |achievement| achievement[:name] }
    assert_equal [ mission.name ], @wrapped.missions
  end

  private

  def create_project(title, **attributes)
    Project.create!(title: title, **attributes).tap { |project| Project::Membership.create!(project: project, user: @user, role: :owner) }
  end
end
