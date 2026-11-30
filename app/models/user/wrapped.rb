# frozen_string_literal: true

# One user's all-time Stardance recap, read straight from existing records.
# The ledger is the source of truth for stardust, so ship payouts are matched
# back to their projects through the ship event's post.
#
# Every query is scoped to the user and runs at most once per instance; the
# rendered page is fragment cached (see app/views/wrapped/index.html.erb).
class User::Wrapped
  LEADERBOARD_CACHE_KEY = "wrapped/leaderboard"
  LEADERBOARD_CACHE_TTL = 10.minutes

  attr_reader :user

  delegate :current_streak, :longest_streak, to: :user

  def initialize(user)
    @user = user
  end

  # The slides in the order they're shown. Each one is a partial in
  # app/views/wrapped/slides/; optional slides only appear when there is
  # something to show.
  def slides
    @slides ||= [
      "intro", "earned", "spent",
      ("biggest_purchase" if biggest_purchase),
      "devlogs", "devlog_breakdown",
      ("most_time" if most_time_project),
      "streaks",
      ("leaderboard" if leaderboard[:rank]),
      "projects",
      ("super_stars" if super_stars.any?),
      ("best_ship" if best_project),
      ("stardust_per_hour" if efficiency_project),
      ("virality" if virality_projects.any?),
      "votes", "reports", "achievements", "missions", "shop", "finale"
    ].compact
  end

  # Stardust

  def categories
    @categories ||= ledger_totals.except(*LedgerEntry::REFUND_LEDGERABLE_TYPES)
                                 .group_by { |type, _| LedgerEntry.category_key_for(type) }
                                 .map { |key, rows| { key: key, label: LedgerEntry::CATEGORIES.dig(key, :label), amount: rows.sum { |_, totals| totals[:earned] } } }
                                 .select { |category| category[:amount].positive? }
                                 .sort_by { |category| -category[:amount] }
  end

  def total_earned = categories.sum { |category| category[:amount] }

  def total_spent = ledger_totals.values.sum { |totals| totals[:spent] }

  def balance = ledger_totals.values.sum { |totals| totals[:earned] - totals[:spent] }

  def biggest_haul
    return @biggest_haul if defined?(@biggest_haul)

    @biggest_haul = user.ledger_entries.earnings.order(amount: :desc).first
  end

  # Shop

  def orders
    @orders ||= user.shop_orders.worth_counting.includes(:shop_item).order(created_at: :desc).to_a
  end

  def orders_spent = ledger_totals.dig(ShopOrder.name, :spent).to_i

  def biggest_purchase
    @biggest_purchase ||= orders.select { |order| order.total_cost_with_modifiers.positive? }.max_by(&:total_cost_with_modifiers)
  end

  # Devlogs

  def devlog_projects
    @devlog_projects ||= devlog_stats.filter_map do |project_id, count, seconds|
      project = projects_by_id[project_id]
      { project: project, count: count, hours: seconds.to_f / 1.hour } if project
    end.sort_by { |entry| [ -entry[:count], -entry[:hours], entry[:project].title ] }
  end

  def total_devlogs = devlog_projects.sum { |entry| entry[:count] }

  def total_devlog_hours = devlog_projects.sum { |entry| entry[:hours] }

  def most_time_project
    entry = devlog_projects.max_by { |item| item[:hours] }
    entry if entry && entry[:hours].positive?
  end

  # Ships

  def shipped_projects
    @shipped_projects ||= projects.select(&:shipped?).map do |project|
      payout = ship_payouts.fetch(project.id, {})
      stardust = payout[:stardust].to_i
      virality = virality_stardust.fetch(project.id, 0)
      hours = project.duration_seconds.to_f / 1.hour

      {
        project: project,
        hours: hours,
        stardust: stardust,
        virality: virality,
        total_stardust: stardust + virality,
        stardust_per_hour: ((stardust + virality) / hours if hours.positive?),
        multiplier: payout[:multiplier]
      }
    end.sort_by { |entry| [ -entry[:total_stardust], -entry[:stardust], entry[:project].title ] }
  end

  def total_hours = shipped_projects.sum { |entry| entry[:hours] }

  def best_project
    entry = shipped_projects.first
    entry if entry && entry[:total_stardust].positive?
  end

  def efficiency_project
    shipped_projects.select { |entry| entry[:stardust_per_hour]&.positive? }.max_by { |entry| entry[:stardust_per_hour] }
  end

  def super_stars
    @super_stars ||= projects.select(&:marked_fire_at).sort_by(&:marked_fire_at)
  end

  def virality_projects
    @virality_projects ||= virality_stardust.filter_map do |project_id, amount|
      project = projects_by_id[project_id]
      { project: project, virality: amount } if project
    end.sort_by { |entry| [ -entry[:virality], entry[:project].title ] }
  end

  # Streaks

  def activity_graph
    @activity_graph ||= begin
      by_date = streak_activities.index_by(&:activity_date)

      {
        active_days: streak_activities.count { |activity| activity.coded_seconds.positive? || activity.completed? },
        total_seconds: streak_activities.sum(&:coded_seconds),
        days: calendar_dates.map do |date|
          activity = by_date[date]
          { date: date, seconds: activity&.coded_seconds.to_i, level: activity_level(activity), sticky: sticky_date?(date) }
        end
      }
    end
  end

  def sticky_days = streak_activities.count { |activity| activity.completed? && sticky_date?(activity.activity_date) }

  def claimed_stickers = sticky_streaks.sum { |run| run.claims.size }

  # Community

  def votes_cast
    @votes_cast ||= user.votes.count
  end

  def reports_count
    @reports_count ||= user.reports.count
  end

  def verdict
    @verdict ||= user.vote_verdict&.verdict.presence || "neutral"
  end

  def missions
    @missions ||= Mission.where(id: user.completed_mission_ids, deleted_at: nil).order(:name).pluck(:name)
  end

  # Mission achievements are resolved in one query rather than one per
  # achievement (which is what User::Achievement#achievement would do).
  def achievements
    @achievements ||= begin
      earned = user.achievements.order(earned_at: :desc).to_a
      mission_slugs = earned.filter_map { |record| mission_slug_for(record) }
      missions_by_slug = Mission.with_deleted.where(slug: mission_slugs).index_by(&:slug)

      earned.filter_map do |record|
        achievement = if ::Achievement.slugged.key?(record.achievement_slug.to_sym)
          ::Achievement.find(record.achievement_slug)
        elsif (mission_slug = mission_slug_for(record))
          Mission::AchievementProxy.new(missions_by_slug[mission_slug], slug: record.achievement_slug)
        end

        { name: achievement.name, date: record.earned_at } if achievement
      end
    end
  end

  # The podium and the total are the same for everyone, so they're cached
  # once for all viewers; only this user's rank is looked up per user.
  def leaderboard
    @leaderboard ||= begin
      scope = User.on_leaderboard
      podium = Rails.cache.fetch(LEADERBOARD_CACHE_KEY, expires_in: LEADERBOARD_CACHE_TTL) do
        {
          total: scope.count,
          top_users: scope.top_by_total_earned(3).pluck(:id, :display_name, :approx_total_earned).map do |id, name, earned|
            { id: id, name: name, earned: earned }
          end
        }
      end

      podium.merge(rank: (scope.total_earned_rank_for(user) if scope.exists?(user.id)))
    end
  end

  private

  # Earned and spent stardust per ledgerable type, in one grouped query.
  def ledger_totals
    @ledger_totals ||= user.ledger_entries
                           .group(:ledgerable_type)
                           .pluck(:ledgerable_type, Arel.sql("SUM(amount) FILTER (WHERE amount > 0)"), Arel.sql("-SUM(amount) FILTER (WHERE amount < 0)"))
                           .to_h { |type, earned, spent| [ type, { earned: earned.to_i, spent: spent.to_i } ] }
  end

  def projects
    @projects ||= user.projects.to_a
  end

  def projects_by_id
    @projects_by_id ||= projects.index_by(&:id)
  end

  # [project_id, devlog count, devlog seconds] for the devlogs this user wrote.
  def devlog_stats
    @devlog_stats ||= Post.of_devlogs(join: true)
                          .where(user_id: user.id, project_id: projects.map(&:id), post_devlogs: { deleted_at: nil })
                          .group(:project_id)
                          .pluck(:project_id, Arel.sql("COUNT(*)"), Arel.sql("SUM(post_devlogs.duration_seconds)"))
  end

  # Each project's ship payouts and the best multiplier the builder earned on
  # it. The multiplier is already baked into the payout; it's only surfaced
  # so the recap can call it out.
  def ship_payouts
    @ship_payouts ||= Post::ShipEvent
                      .joins(:post, :ledger_entries)
                      .where(ledger_entries: { user_id: user.id })
                      .pluck("posts.project_id", "ledger_entries.amount", "post_ship_events.multiplier")
                      .each_with_object({}) do |(project_id, amount, multiplier), payouts|
                        payout = payouts[project_id] ||= { stardust: 0, multiplier: nil }
                        payout[:stardust] += amount.to_i
                        payout[:multiplier] = [ payout[:multiplier].to_f, multiplier.to_f ].max if multiplier
                      end
  end

  def virality_stardust
    @virality_stardust ||= user.ledger_entries.earnings.where(ledgerable_type: Project.name).group(:ledgerable_id).sum(:amount)
  end

  def streak_activities
    @streak_activities ||= user.streak_activities.order(:activity_date).to_a
  end

  def sticky_streaks
    @sticky_streaks ||= user.sticky_streaks.includes(:claims).to_a
  end

  def sticky_date?(date) = sticky_streaks.any? { |run| run.covers?(date) }

  def calendar_dates
    StreakActivity::CALENDAR_FIRST_MONTH.beginning_of_week(:sunday)..StreakActivity::CALENDAR_LAST_MONTH.end_of_month.end_of_week(:sunday)
  end

  def activity_level(activity)
    seconds = activity&.coded_seconds.to_i

    if seconds >= 2.hours then 4
    elsif seconds >= 1.hour then 3
    elsif activity&.completed? then 2
    elsif seconds.positive? then 1
    else 0
    end
  end

  def mission_slug_for(record)
    Mission::AchievementProxy::SLUG_RE.match(record.achievement_slug.to_s)&.[](:mission_slug)
  end
end
