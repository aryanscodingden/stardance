class WrappedController < ApplicationController
  def index
    authorize :wrapped

    @body_class = "app-layout-page"
    @wrapped = User::Wrapped.new(current_user)
  end
end
