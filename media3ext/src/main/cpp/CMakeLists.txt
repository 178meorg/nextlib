# For more information about using CMake with Android Studio, read the
# documentation: https://d.android.com/studio/projects/add-native-code.html

# Sets the minimum version of CMake required to build the native library.

cmake_minimum_required(VERSION 3.22.1)

# Declares and names the project.

project("media3ext")

set(ffmpeg_dir ${CMAKE_SOURCE_DIR}/../../../../ffmpeg/output)
set(ffmpeg_libs ${ffmpeg_dir}/lib/${ANDROID_ABI})

include_directories(${ffmpeg_dir}/include/${ANDROID_ABI})

set(
        # List variable name
        ffmpeg_libs_names
        # Values in the list
        avutil avcodec avformat swresample swscale ass)

foreach (ffmpeg_lib_name ${ffmpeg_libs_names})
    add_library(
            ${ffmpeg_lib_name}
            SHARED
            IMPORTED)
    set_target_properties(
            ${ffmpeg_lib_name}
            PROPERTIES
            IMPORTED_LOCATION
            ${ffmpeg_libs}/lib${ffmpeg_lib_name}.so)
endforeach ()

add_library(${CMAKE_PROJECT_NAME} SHARED
        # List C/C++ source files with relative paths to this CMakeLists.txt.
        ffextractor.cpp
        ffmain.cpp
        ffcommon.cpp
        ffaudio.cpp
        ffvideo.cpp
        fftext.cpp
        ffdovi.cpp)

# Dolby Vision RPU parser (Rust dolby_vision crate), built by dovi/build.sh.
set(dovi_lib ${CMAKE_SOURCE_DIR}/../../../../dovi/output/lib/${ANDROID_ABI}/liblzc_dovi.a)
if (NOT EXISTS ${dovi_lib})
    message(FATAL_ERROR "Build libdovi first: dovi/build.sh")
endif ()
add_library(lzc_dovi STATIC IMPORTED)
set_target_properties(lzc_dovi PROPERTIES IMPORTED_LOCATION ${dovi_lib})

set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -Wl,-z,max-page-size=16384 -Wl,--exclude-libs,liblzc_dovi.a")

target_link_libraries(${CMAKE_PROJECT_NAME}
        # List libraries link to the target library
        log
        android
        jnigraphics
        z
        lzc_dovi
        dl
        m
        ${ffmpeg_libs_names})
