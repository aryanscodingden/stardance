# frozen_string_literal: true

# One user's all-time Stardance recap, read from existing records. The page
# that shows it is fragment cached, so this runs once per user per half hour.
class User::Wrapped
  attr_reader :user

  def initialize(user)
    @user = user
  end

  # Each slide is a partial in app/views/wrapped/slides/, shown in this order.
  def slides
    @slides ||= [
      "intro", "earned", "spent", ("biggest_purchase" if biggest_purchase),
      "devlogs", "devlog_breakdown", ("most_time" if most_time_project),
      "streaks", ("leaderboard" if leaderboard[:rank]),
      "projects", ("super_stars" if super_stars.any?), ("best_ship" if best_project),
      ("stardust_per_hour" if efficiency_project), ("virality" if virality_projects.any?),
      "votes", "reports", "achievements", "missions", "shop", "finale"
    ].compact
  end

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

  def orders_spent = ledger_totals.dig(ShopOrder.name, :spent).to_i

  def biggest_haul
    @biggest_haul ||= user.ledger_entries.earnings.order(amount: :desc).first
  end

  def orders
    @orders ||= user.shop_orders.worth_counting.includes(:shop_item).order(created_at: :desc).to_a
  end

  def biggest_purchase = orders.select { |order| order.total_cost_with_modifiers.positive? }.max_by(&:total_cost_with_modifiers)

  def devlog_projects
    @devlog_projects ||= devlog_stats.filter_map { |id, count, seconds| { project: projects_by_id[id], count: count, hours: seconds.to_f / 1.hour } if projects_by_id[id] }
                                     .sort_by { |entry| [ -entry[:count], -entry[:hours] ] }
  end

  def total_devlogs = devlog_projects.sum { |entry| entry[:count] }

  def total_devlog_hours = devlog_projects.sum { |entry| entry[:hours] }

  def most_time_project = devlog_projects.select { |entry| entry[:hours].positive? }.max_by { |entry| entry[:hours] }

  def shipped_projects
    @shipped_projects ||= projects.select(&:shipped?).map do |project|
      stardust, multiplier = ship_payouts.fetch(project.id, [ 0, nil ])
      virality = virality_stardust.fetch(project.id, 0)
      hours = project.duration_seconds.to_f / 1.hour
      total = stardust + virality

      { project: project, hours: hours, stardust: stardust, virality: virality, total_stardust: total,
        stardust_per_hour: (total / hours if hours.positive?), multiplier: multiplier }
    end.sort_by { |entry| [ -entry[:total_stardust], -entry[:stardust] ] }
  end

  def total_hours = shipped_projects.sum { |entry| entry[:hours] }

  def best_project = shipped_projects.first&.then { |entry| entry if entry[:total_stardust].positive? }

  def efficiency_project = shipped_projects.select { |entry| entry[:stardust_per_hour]&.positive? }.max_by { |entry| entry[:stardust_per_hour] }

  def super_stars
    @super_stars ||= projects.select(&:marked_fire_at).sort_by(&:marked_fire_at)
  end

  def virality_projects
    @virality_projects ||= virality_stardust.filter_map { |id, amount| { project: projects_by_id[id], virality: amount } if projects_by_id[id] }
                                            .sort_by { |entry| -entry[:virality] }
  end

  def activity_graph
    @activity_graph ||= begin
      by_date = streak_activities.index_by(&:activity_date)
      dates = StreakActivity::CALENDAR_FIRST_MONTH.beginning_of_week(:sunday)..StreakActivity::CALENDAR_LAST_MONTH.end_of_month.end_of_week(:sunday)

      {
        active_days: streak_activities.count { |activity| activity.coded_seconds.positive? || activity.completed? },
        total_seconds: streak_activities.sum(&:coded_seconds),
        days: dates.map { |date| { date: date, seconds: by_date[date]&.coded_seconds.to_i, level: activity_level(by_date[date]), sticky: sticky_date?(date) } }
      }
    end
  end

  def sticky_days = streak_activities.count { |activity| activity.completed? && sticky_date?(activity.activity_date) }

  def claimed_stickers = sticky_streaks.sum { |run| run.claims.size }

  def achievements
    @achievements ||= user.achievements.order(earned_at: :desc).filter_map { |record| record.achievement&.then { |achievement| { name: achievement.name, date: record.earned_at } } }
  end

  def missions
    @missions ||= Mission.where(id: user.completed_mission_ids, deleted_at: nil).order(:name).pluck(:name)
  end

  # The podium and total are the same for everyone, so they're cached once.
  def leaderboard
    @leaderboard ||= begin
      scope = User.on_leaderboard
      podium = Rails.cache.fetch("wrapped/leaderboard", expires_in: 10.minutes) do
        { total: scope.count, top_users: scope.top_by_total_earned(3).pluck(:id, :display_name, :approx_total_earned) }
      end
      podium.merge(rank: (scope.total_earned_rank_for(user) if scope.exists?(user.id)))
    end
  end

  private

  # { ledgerable_type => { earned:, spent: } } in one grouped query.
  def ledger_totals
    @ledger_totals ||= user.ledger_entries.group(:ledgerable_type)
                           .pluck(:ledgerable_type, Arel.sql("SUM(amount) FILTER (WHERE amount > 0)"), Arel.sql("-SUM(amount) FILTER (WHERE amount < 0)"))
                           .to_h { |type, earned, spent| [ type, { earned: earned.to_i, spent: spent.to_i } ] }
  end

  def projects
    @projects ||= user.projects.to_a
  end

  def projects_by_id
    @projects_by_id ||= projects.index_by(&:id)
  end

  def devlog_stats
    @devlog_stats ||= Post.of_devlogs(join: true)
                          .where(user_id: user.id, project_id: projects.map(&:id), post_devlogs: { deleted_at: nil })
                          .group(:project_id)
                          .pluck(:project_id, Arel.sql("COUNT(*)"), Arel.sql("SUM(post_devlogs.duration_seconds)"))
  end

  # { project_id => [ ship stardust, best multiplier ] }
  def ship_payouts
    @ship_payouts ||= Post::ShipEvent.joins(:post, :ledger_entries).where(ledger_entries: { user_id: user.id })
                                     .group("posts.project_id")
                                     .pluck("posts.project_id", Arel.sql("SUM(ledger_entries.amount)"), Arel.sql("MAX(post_ship_events.multiplier)"))
                                     .to_h { |id, stardust, multiplier| [ id, [ stardust.to_i, multiplier&.to_f ] ] }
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

  def activity_level(activity)
    seconds = activity&.coded_seconds.to_i
    if seconds >= 2.hours then 4
    elsif seconds >= 1.hour then 3
    elsif activity&.completed? then 2
    elsif seconds.positive? then 1
    else 0
    end
  end
end
