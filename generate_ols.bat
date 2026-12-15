@echo off
REM Generate ols.json for darkwings-dgui (Odin Language Server).
setlocal enabledelayedexpansion
set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"
set "ROOT_JSON=%ROOT:\=/%"
(
	echo {
	echo 	"$schema": "https://raw.githubusercontent.com/DanielGavin/ols/master/misc/ols.schema.json",
	echo 	"collections": [
	echo 		{ "name": "dgui", "path": "!ROOT_JSON!" }
	echo 	],
	echo 	"checker_args": "-vet -strict-style -no-entry-point",
	echo 	"enable_document_symbols": true,
	echo 	"enable_hover": true,
	echo 	"enable_references": true,
	echo 	"profile": "default",
	echo 	"profiles": [
	echo 		{
	echo 			"name": "default",
	echo 			"os": "windows",
	echo 			"arch": "amd64",
	echo 			"checker_path": ["dgui"],
	echo 			"exclude_path": ["bin", "dist"]
	echo 		}
	echo 	]
	echo }
) > "%ROOT%\ols.json"
echo generated %ROOT%\ols.json
exit /b 0
