// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  task.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include "identity/id.h"
#include <any>
#include <coroutine>
#include <exception>
#include <optional>
#include <utility>
#include <type_traits>
namespace atg {
/// Sentinel tag returned via `co_return atg::keepValue;` to preserve an attribute's
/// existing value and version without committing a new result.
struct KeepValue {};
/// Global instance of ``KeepValue`` for use in `co_return atg::keepValue`.
inline constexpr KeepValue keepValue{};

/// C++20 coroutine return type for reactive rules evaluated on ``Graph``'s explicit update stack.
///
/// Rules suspend when awaiting ``Context::read`` (or its variants) and resume once the
/// requested dependency has been brought up to date, avoiding system-stack recursion.
class RuleTask {
public:
    /// Coroutine promise storing the suspended read request, final value, or captured exception.
    struct promise_type {
        promise_type() = default;
        std::optional<std::any> result;
        std::exception_ptr error;
        Id requested;
        bool dependency = true;
        bool syncMainRef = false;
/// Returns the task owning this coroutine frame.
        RuleTask get_return_object() {
            return RuleTask{std::coroutine_handle<promise_type>::from_promise(*this)};
        }
/// Starts the rule suspended until graph evaluation resumes it.
        std::suspend_always initial_suspend() noexcept { return {}; }
/// Keeps the completed frame alive until the task is destroyed.
        std::suspend_always final_suspend() noexcept { return {}; }
        template<class T> requires (!std::is_same_v<std::remove_cvref_t<T>, KeepValue>)
/// Stores the rule result in the coroutine promise.
        void return_value(T&& value) { result = std::any(std::forward<T>(value)); }
/// Preserves the attribute value without producing a new result.
        void return_value(KeepValue) {}
/// Captures a rule exception for graph evaluation to rethrow.
        void unhandled_exception() { error = std::current_exception(); }
    };
    using Handle = std::coroutine_handle<promise_type>;
private:
    Handle handle_;
public:
/// Takes ownership of a coroutine handle.
    explicit RuleTask(Handle handle) : handle_(handle) {}
/// Transfers ownership of another task's coroutine frame.
    RuleTask(RuleTask&& other) noexcept : handle_(std::exchange(other.handle_, {})) {}
/// Replaces this task with another coroutine frame.
    RuleTask& operator=(RuleTask&& other) noexcept {
        if (this != &other) { if (handle_) handle_.destroy(); handle_ = std::exchange(other.handle_, {}); }
        return *this;
    }
    RuleTask(const RuleTask&) = delete;
/// Destroys the owned coroutine frame.
    ~RuleTask() { if (handle_) handle_.destroy(); }
    /// Resumes the coroutine until its next read suspension or completion.
    void resume() { handle_.resume(); }
    /// Returns `true` if the coroutine has reached final suspension.
    bool done() const { return handle_.done(); }
    /// Returns the coroutine's promise object.
    promise_type& promise() { return handle_.promise(); }
};
}
