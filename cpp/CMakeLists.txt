cmake_minimum_required(VERSION 3.16)
project(tanbal_cpp LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

find_package(PkgConfig REQUIRED)
pkg_check_modules(GST REQUIRED
  gstreamer-1.0
  gstreamer-sdp-1.0
  gstreamer-webrtc-1.0
  glib-2.0
  gobject-2.0
)

include(FetchContent)
FetchContent_Declare(httplib
  GIT_REPOSITORY https://github.com/yhirose/cpp-httplib.git
  GIT_TAG v0.18.3)
FetchContent_Declare(json
  GIT_REPOSITORY https://github.com/nlohmann/json.git
  GIT_TAG v3.11.3)
FetchContent_MakeAvailable(httplib json)

add_executable(tanbal-cpp
  src/main.cpp
  src/webrtc_pipeline.cpp
)

target_include_directories(tanbal-cpp PRIVATE ${GST_INCLUDE_DIRS} src)
target_link_libraries(tanbal-cpp PRIVATE
  ${GST_LIBRARIES}
  httplib::httplib
  nlohmann_json::nlohmann_json
)
target_compile_options(tanbal-cpp PRIVATE ${GST_CFLAGS_OTHER})
