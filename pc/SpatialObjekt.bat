@echo off
title SpatialObjekt
cd /d "%~dp0"
set "PATH=%USERPROFILE%\.pixi\bin;%PATH%"
where pixi >nul 2>nul
if errorlevel 1 (
    echo Setting up. The first start downloads the tools and can take several minutes.
    powershell -NoProfile -ExecutionPolicy Bypass -Command "irm -useb https://pixi.sh/install.ps1 | iex"
)
where pixi >nul 2>nul
if errorlevel 1 (
    echo.
    echo Setup did not finish. Install pixi from https://pixi.sh and start this again.
    pause
    exit /b 1
)
pixi run app %1
if errorlevel 1 pause
