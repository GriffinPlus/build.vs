Set-StrictMode -Version latest
$ErrorActionPreference = "Stop"
[String]$ScriptDir = Split-Path $script:MyInvocation.MyCommand.Path

Import-Module "$ScriptDir\Helper.psm1"
Import-Module "$ScriptDir\Configuration.psm1"

# -------------------------------------------------------------------------------------------------------------------------------------

function PublishNuGet
{
	Param
	(
		[Parameter()][string] $MsbuildVerbosity = 'minimal',
		[Parameter()][switch] $PauseOnError
	)

	Try
	{
		Write-Host -ForegroundColor "Green" "Publishing NuGet packages..."
		$cmd = @($MsbuildPath)
		$cmd += "$ScriptDir\NuGet.msbuild"
		$cmd += "/verbosity:$MsbuildVerbosity"
		$cmd += "/t:Publish"
		EnvRunExec ($cmd)
	}
	Catch [Exception]
	{
		# tell the caller it has all gone wrong
		echo $_.Exception|format-list -force
		if ($PauseOnError) {
			Read-Host "Press ANY key..."
		}
		exit(-1)
	}
}

function PublishNuGetToDeveloperFeed
{
	Param
	(
		[Parameter()][string] $MsbuildVerbosity = 'minimal',
		[Parameter()][switch] $PauseOnError
	)

	$OldNuGetFeedPath = $env:GP_DEV_BUILD_NUGETFEED_PATH

	Try
	{
		$env:GP_DEV_BUILD_NUGETFEED_PATH = "C:\Griffin+ Developer NuGet Feed"

		Write-Host -ForegroundColor "Green" "Publishing NuGet packages on local feed '$env:GP_DEV_BUILD_NUGETFEED_PATH'..."
		$cmd = @($MsbuildPath)
		$cmd += "$ScriptDir\NuGet.msbuild"
		$cmd += "/verbosity:$MsbuildVerbosity"
		$cmd += "/t:PublishLocal"
		# set the system environment variable GP_DEV_BUILD_NUGETFEED_OVERWRITE to 1/true to overwrite already existing packages
		$overwrite = $env:GP_DEV_BUILD_NUGETFEED_OVERWRITE -in @('1', 'true', 'yes', 'on')
		if ($overwrite) {
			Write-Host -ForegroundColor "Yellow" "Existing packages in the local feed will be overwritten (GP_DEV_BUILD_NUGETFEED_OVERWRITE=$env:GP_DEV_BUILD_NUGETFEED_OVERWRITE)."
		}
		$cmd += "/p:OverwriteExistingPackages=$($overwrite.ToString().ToLowerInvariant())"
		EnvRunExec ($cmd)
	}
	Catch [Exception]
	{
		# tell the caller it has all gone wrong
		echo $_.Exception|format-list -force
		if ($PauseOnError) {
			Read-Host "Press ANY key..."
		}
		exit(-1)
	}
	Finally
	{
		$env:GP_DEV_BUILD_NUGETFEED_PATH = $OldNuGetFeedPath
	}
}