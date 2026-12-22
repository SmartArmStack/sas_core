#!/usr/bin/env bash
# Integration smoke test for the sas_core thin wrapper.
#
# Runs inside the docker environment provided by docker/compose.yml:
#   [1/4] colcon build of the wrapper package
#   [2/4] Python shim smoke test (sas_core -> marinholab.sas.core)
#   [3/4] C++ downstream package: find_package(sas_core), each compatibility
#         header on its own, and the names in the legacy namespace sas
#   [4/4] C++ namespace-ambiguity regression test (downstream-style consumer
#         with `using namespace rclcpp;` + bare `Clock` in `namespace sas`)
#
# CI runs this with `docker compose up --abort-on-container-failure`, so a
# failing check fails the build. Plain `docker compose up` exits 0 even when
# a check fails.
set -e

cd /root/sas_core_devel/src/

echo '=== [1/4] colcon build (thin wrapper) ==='
colcon build

echo '=== [2/4] Python shim smoke test ==='
source install/setup.bash
python3 sas_core/scripts/sas_core_smoke_test.py

echo '=== [3/4] C++ downstream package with the compatibility headers ==='
SAS_INC=/root/sas_core_devel/src/install/sas_core/include
CONSUMER=/tmp/sas_core_consumer
mkdir -p "${CONSUMER}"

cat > "${CONSUMER}/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.16)
project(consumer CXX)
find_package(sas_core REQUIRED)
# Each header has to work without the others, so each one has its own source file.
foreach(HEADER ${HEADERS})
    string(MAKE_C_IDENTIFIER ${HEADER} NAME)
    file(WRITE ${CMAKE_BINARY_DIR}/${NAME}.cpp "#include <${HEADER}>\nusing namespace sas;\n")
    list(APPEND SOURCES ${CMAKE_BINARY_DIR}/${NAME}.cpp)
endforeach()
add_executable(consumer main.cpp ${SOURCES})
target_link_libraries(consumer sas_core::sas_core)
CMAKE

cat > "${CONSUMER}/main.cpp" <<'CPP'
#include <atomic>
#include <iostream>
#include <memory>
#include <stdexcept>

#include <sas_core/eigen3_std_conversions.hpp>
#include <sas_core/examples/sas_robot_driver_example.hpp>
#include <sas_core/sas_clock.hpp>
#include <sas_core/sas_core.hpp>
#include <sas_core/sas_object.hpp>
#include <sas_core/sas_robot_driver.hpp>
#include <sas_core/sas_shutdown_signaler.hpp>
#include <sas_core/sas_thread_manager.hpp>

class Consumer : private sas::Object
{
public:
    Consumer() : sas::Object("sas::Consumer") {}
};

int main()
{
    const Consumer consumer;
    sas::Clock clock(0.01);
    clock.init();
    clock.update_and_sleep();
    std::cout << "elapsed=" << clock.get_elapsed_time_sec()
              << " mean=" << clock.get_statistics(sas::Statistics::Mean, sas::Clock::TimeType::Idle) << std::endl;

    std::atomic_bool stop{false};
    const auto shutdown_signaler = std::make_shared<sas::ShutdownSignaler>(&stop);
    sas::RobotDriverExampleConfiguration configuration;
    configuration.joint_limits = {sas::std_vector_double_to_vectorxd({-1.0, -1.0}),
                                  sas::std_vector_double_to_vectorxd({1.0, 1.0})};
    configuration.initial_joint_positions = sas::concatenate(Eigen::VectorXd::Zero(1), Eigen::VectorXd::Ones(1));
    const std::shared_ptr<sas::RobotDriver> driver =
        std::make_shared<sas::RobotDriverExample>(configuration, shutdown_signaler);
    driver->connect();
    driver->initialize();
    if (driver->get_joint_positions() != configuration.initial_joint_positions)
        throw std::runtime_error("The example driver has other joint positions.");
    driver->deinitialize();
    driver->disconnect();

    std::atomic_int calls{0};
    {
        sas::ThreadManager thread_manager("consumer", 0.001, [&calls]() { calls++; });
        thread_manager.start();
        while (calls == 0)
            clock.update_and_sleep();
    }
    std::cout << "C++ compat OK" << std::endl;
    return 0;
}
CPP

HEADERS="$(cd sas_core/include && find sas_core -name '*.hpp' | sort | paste -sd ';')"
echo "headers: ${HEADERS}"
cmake -S "${CONSUMER}" -B "${CONSUMER}/build" -DHEADERS="${HEADERS}"
cmake --build "${CONSUMER}/build"
"${CONSUMER}/build/consumer"

echo '=== [4/4] C++ namespace-ambiguity regression test (downstream-style) ==='
# Reproduces SmartArmStack/smart_arm_stack_ROS2 PPA build failure:
# a downstream package does `using namespace rclcpp;` and declares a bare
# `Clock` inside `namespace sas`. With the thin wrapper's using-directive
# shim, `Clock` was ambiguous between rclcpp::Clock and
# marinholab::sas::core::Clock. The `using Clock = ...` declaration in the
# shim makes it a real member of `namespace sas`, shadowing rclcpp::Clock.
#
# A minimal `rclcpp` stub (Clock + Node) is used instead of the full rclcpp
# runtime: the bug is purely about *name lookup*, and a stub rclcpp::Clock /
# rclcpp::Node is name-lookup-identical to the real ones. This keeps the test
# hermetic and independent of the ROS include layout.
STUB=/tmp/sas_ambig_stub/rclcpp
mkdir -p "${STUB}"
cat > "${STUB}/rclcpp.hpp" <<'CPP'
#pragma once
#include <memory>
namespace rclcpp
{
    class Clock {};
    class Node  { public: std::shared_ptr<Clock> get_clock() { return nullptr; } };
}
CPP

cat > /tmp/sas_core_ambig_test.cpp <<'CPP'
#include <memory>
#include <rclcpp/rclcpp.hpp>
#include <sas_core/sas_clock.hpp>

using namespace rclcpp;

namespace sas
{
class Consumer
{
private:
    std::shared_ptr<Node> node_;  // must resolve to rclcpp::Node
    Clock clock_;                 // must resolve to marinholab::sas::core::Clock
public:
    void use()
    {
        clock_.init();            // core Clock::init()
        (void)node_;
    }
};
}

int main()
{
    return 0;
}
CPP

g++ /tmp/sas_core_ambig_test.cpp -c -o /tmp/sas_core_ambig_test.o \
    -I"${STUB%/*}" -I"${SAS_INC}"
echo 'Ambiguity regression test compiled (no ambiguous Clock).'

echo '=== ALL CHECKS PASSED ==='
