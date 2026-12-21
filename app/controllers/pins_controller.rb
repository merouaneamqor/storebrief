# People who joined by link choose a four-digit PIN to sign back in at their store.
class PinsController < ApplicationController
  before_action :require_link_member

  def edit
  end

  def update
    pin = params[:pin].to_s
    if pin != params[:pin_confirmation].to_s
      flash.now[:alert] = t("store_access.pin.mismatch")
      render :edit, status: :unprocessable_entity
    elsif current_user.update(pin: pin, pin_failed_attempts: 0, pin_locked_until: nil)
      redirect_to today_path, notice: t("store_access.pin.saved")
    else
      flash.now[:alert] = t("store_access.pin.format")
      render :edit, status: :unprocessable_entity
    end
  end

  private

  def require_link_member
    redirect_to app_root_path unless current_user&.joined_by_link?
  end
end
