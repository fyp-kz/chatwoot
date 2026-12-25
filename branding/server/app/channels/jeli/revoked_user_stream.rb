module Jeli::RevokedUserStream
  def transmit(*args, **kwargs)
    # 4.17.1 caches RoomChannel's user and has no Connection identifiers to disconnect by user.
    # Recheck the persisted cable credential and the membership before sending any event from an existing subscription.
    if @current_user.is_a?(User) && !jeli_allowed?
      stop_all_streams
      connection.close(reconnect: false)
      return
    end

    super
  end

  private

  def jeli_allowed?
    user = User.where(id: @current_user.id, pubsub_token: params[:pubsub_token])
    user = user.joins(:account_users).where(account_users: { account_id: @current_account.id }) if @current_account
    user.exists?
  end
end
