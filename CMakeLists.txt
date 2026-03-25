
cmake_minimum_required(VERSION 3.21)

project(raylite-raylib LANGUAGES C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)


set(BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(BUILD_GAMES OFF CACHE BOOL "" FORCE)
set(BUILD_TESTING OFF CACHE BOOL "" FORCE)

include(FetchContent)
FetchContent_Declare(
    raylib
    GIT_REPOSITORY https://github.com/raysan5/raylib.git
    GIT_TAG master
    GIT_SHALLOW TRUE
)

FetchContent_MakeAvailable(raylib)


file(GLOB_RECURSE RAYLITE_SOURCES CONFIGURE_DEPENDS

    "${CMAKE_SOURCE_DIR}/src/*.c"
)

add_executable(raylite ${RAYLITE_SOURCES})

if(WIN32 AND EXISTS "${CMAKE_SOURCE_DIR}/res.rc")
    target_sources(raylite PRIVATE "${CMAKE_SOURCE_DIR}/res.rc")
endif()

target_include_directories(raylite PRIVATE "${CMAKE_SOURCE_DIR}/src")
target_link_libraries(raylite PRIVATE raylib)

if(WIN32)
    target_compile_definitions(raylite PRIVATE LUA_USE_POPEN)
    set_target_properties(raylite PROPERTIES WIN32_EXECUTABLE TRUE)
else()
    target_compile_definitions(raylite PRIVATE LUA_USE_POSIX)
    target_link_libraries(raylite PRIVATE m)
endif()

if(MSVC)
    target_compile_options(raylite PRIVATE /W4)
else()
    target_compile_options(raylite PRIVATE
        -Wall
        -fno-strict-aliasing
        $<$<CONFIG:Release>:-O3>
        $<$<CONFIG:RelWithDebInfo>:-O3;-g>
        $<$<CONFIG:Debug>:-g>
    )
endif()

set_target_properties(raylite PROPERTIES OUTPUT_NAME "raylite")
