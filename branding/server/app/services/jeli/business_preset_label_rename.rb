# Сток переименовывает категорию только в диалогах и у клиентов: правила и макросы ставят старое имя, папки пустеют.
module Jeli::BusinessPresetLabelRename
  # Сначала правила: иначе новое сообщение успеет получить старое имя уже после обхода диалогов.
  def perform
    account.automation_rules.find_each do |rule|
      rename(rule, actions: in_actions(rule.actions), conditions: in_filters(rule.conditions))
    end
    account.macros.find_each { |macro| rename(macro, actions: in_actions(macro.actions)) }
    account.custom_filters.find_each do |folder|
      rename(folder, query: folder.query.merge('payload' => in_filters(folder.query['payload']))) if folder.query['payload'].present?
    end
    super
  end

  private

  def rename(record, columns)
    record.assign_attributes(columns)
    return unless record.changed?

    # Обычное сохранение правила сбросило бы его отложенные запуски и счётчик ошибок.
    # Папке нужны её обработчики: они сбрасывают счётчик непрочитанных.
    record.is_a?(CustomFilter) ? record.save!(validate: false) : record.update_columns(record.changes.transform_values(&:last))
  end

  def in_actions(actions)
    swap(actions, 'action_params') { |action| %w[add_label remove_label].include?(action['action_name']) }
  end

  def in_filters(filters)
    swap(filters, 'values') { |filter| filter['attribute_key'] == 'labels' }
  end

  def swap(rows, key)
    return rows unless rows.is_a?(Array) # пустое значение колонки: {} или "{}"

    rows.map do |row|
      next row unless yield(row) && row[key].is_a?(Array)

      row.merge(key => row[key].map { |value| value == old_label_title ? new_label_title : value })
    end
  end
end
