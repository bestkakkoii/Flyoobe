# Windows PowerShell 5.1. Dot-sourcing defines read-only probes and pure policy functions.
# CPUID: https://learn.microsoft.com/cpp/intrinsics/popcnt16-popcnt-popcnt64
# Power layout: https://learn.microsoft.com/windows/win32/api/winnt/ns-winnt-system_power_capabilities
# A denied Add-Type or executable-page transition is a probe failure, never consent to relax policy.
$script:hardware_probe_source = @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace onestep_upgrade
{
    public static class hardware_probe
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct system_info
        {
            public ushort architecture;
            public ushort reserved;
            public uint page_size;
            public IntPtr minimum_address;
            public IntPtr maximum_address;
            public UIntPtr active_processor_mask;
            public uint processor_count;
            public uint processor_type;
            public uint allocation_granularity;
            public ushort processor_level;
            public ushort processor_revision;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct memory_status
        {
            public uint length;
            public uint load;
            public ulong total_physical;
            public ulong available_physical;
            public ulong total_page_file;
            public ulong available_page_file;
            public ulong total_virtual;
            public ulong available_virtual;
            public ulong available_extended_virtual;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct battery_scale
        {
            public uint granularity;
            public uint capacity;
        }

        // BOOLEAN is one byte; BOOL would silently corrupt the following offsets.
        [StructLayout(LayoutKind.Sequential)]
        private struct power_capabilities
        {
            public byte power_button;
            public byte sleep_button;
            public byte lid;
            public byte system_s1;
            public byte system_s2;
            public byte system_s3;
            public byte system_s4;
            public byte system_s5;
            public byte hiber_file;
            public byte full_wake;
            public byte video_dim;
            public byte apm;
            public byte ups;
            public byte thermal_control;
            public byte processor_throttle;
            public byte processor_min_throttle;
            public byte processor_max_throttle;
            public byte fast_system_s4;
            public byte hiberboot;
            public byte wake_alarm;
            public byte aoac;
            public byte disk_spin_down;
            public byte hiber_file_type;
            public byte aoac_connectivity;
            public byte spare_0;
            public byte spare_1;
            public byte spare_2;
            public byte spare_3;
            public byte spare_4;
            public byte spare_5;
            public byte batteries_present;
            public byte batteries_short_term;
            public battery_scale scale_0;
            public battery_scale scale_1;
            public battery_scale scale_2;
            public int ac_online_wake;
            public int soft_lid_wake;
            public int rtc_wake;
            public int minimum_device_wake;
            public int default_low_latency_wake;
        }

        public sealed class hardware_snapshot
        {
            public string native_architecture;
            public uint logical_processors;
            public ulong memory_bytes;
            public ulong usable_memory_bytes;
            public bool has_battery;
            public bool modern_standby;
            public bool? sse42;
            public bool? popcnt;
            public uint? cpuid_leaf_one_ecx;
        }

        [DllImport("kernel32.dll", ExactSpelling = true)]
        private static extern void GetNativeSystemInfo(out system_info value);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern uint GetActiveProcessorCount(ushort group_number);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GlobalMemoryStatusEx(ref memory_status value);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetPhysicallyInstalledSystemMemory(out ulong memory_kilobytes);

        [DllImport("kernel32.dll", ExactSpelling = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsProcessorFeaturePresent(uint feature);

        [DllImport("powrprof.dll", ExactSpelling = true)]
        private static extern uint CallNtPowerInformation(int level, IntPtr input,
            uint input_length, out power_capabilities output, uint output_length);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size,
            uint allocation_type, uint protection);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool VirtualProtect(IntPtr address, UIntPtr size,
            uint new_protection, out uint old_protection);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool FlushInstructionCache(IntPtr process, IntPtr address, UIntPtr size);

        [DllImport("kernel32.dll", ExactSpelling = true)]
        private static extern IntPtr GetCurrentProcess();

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool VirtualFree(IntPtr address, UIntPtr size, uint free_type);

        [UnmanagedFunctionPointer(CallingConvention.Winapi)]
        private delegate uint cpuid_leaf_one();

        private static Win32Exception native_error(string operation)
        {
            int error_code = Marshal.GetLastWin32Error();
            string original_message = new Win32Exception(error_code).Message;
            return new Win32Exception(error_code, operation + ": Win32 " + error_code + " - " + original_message);
        }

        private static uint read_cpuid_leaf_one_ecx()
        {
            // Windows x64 ABI: preserve nonvolatile RBX; no arguments, calls, or stack locals.
            // push rbx; mov eax,1; xor ecx,ecx; cpuid; mov eax,ecx; pop rbx; ret
            byte[] instructions = { 0x53, 0xB8, 0x01, 0x00, 0x00, 0x00, 0x33,
                0xC9, 0x0F, 0xA2, 0x8B, 0xC1, 0x5B, 0xC3 };
            UIntPtr size = new UIntPtr((uint)instructions.Length);
            IntPtr address = VirtualAlloc(IntPtr.Zero, size, 0x3000, 0x04);
            if (address == IntPtr.Zero)
            {
                throw native_error("hardware.cpuid.VirtualAlloc failed");
            }

            Exception primary_error = null;
            try
            {
                Marshal.Copy(instructions, 0, address, instructions.Length);
                uint old_protection;
                if (!VirtualProtect(address, size, 0x20, out old_protection))
                {
                    throw native_error("hardware.cpuid.VirtualProtect(RX) failed; executable-memory policy was not changed");
                }
                if (!FlushInstructionCache(GetCurrentProcess(), address, size))
                {
                    throw native_error("hardware.cpuid.FlushInstructionCache failed");
                }
                cpuid_leaf_one execute = (cpuid_leaf_one)Marshal.GetDelegateForFunctionPointer(
                    address, typeof(cpuid_leaf_one));
                return execute();
            }
            catch (Exception error)
            {
                primary_error = error;
                throw;
            }
            finally
            {
                if (!VirtualFree(address, UIntPtr.Zero, 0x8000))
                {
                    Win32Exception cleanup_error = native_error("hardware.cpuid.VirtualFree failed");
                    if (primary_error != null)
                    {
                        throw new AggregateException("CPUID probe failed and its allocation could not be released",
                            primary_error, cleanup_error);
                    }
                    throw cleanup_error;
                }
            }
        }

        public static hardware_snapshot capture()
        {
            system_info system;
            GetNativeSystemInfo(out system);
            string architecture;
            switch (system.architecture)
            {
                case 0: architecture = "x86"; break;
                case 9: architecture = "amd64"; break;
                case 12: architecture = "arm64"; break;
                default:
                    throw new PlatformNotSupportedException("hardware.architecture: unknown native value " + system.architecture);
            }

            uint logical_processors = GetActiveProcessorCount(0xFFFF);
            if (logical_processors == 0)
            {
                throw native_error("hardware.GetActiveProcessorCount failed");
            }
            memory_status memory = new memory_status();
            memory.length = (uint)Marshal.SizeOf(typeof(memory_status));
            if (!GlobalMemoryStatusEx(ref memory))
            {
                throw native_error("hardware.GlobalMemoryStatusEx failed");
            }
            // Firmware reservations must not turn an installed 4 GiB machine into a false RAM block.
            ulong installed_kilobytes;
            if (!GetPhysicallyInstalledSystemMemory(out installed_kilobytes))
            {
                throw native_error("hardware.GetPhysicallyInstalledSystemMemory failed");
            }
            power_capabilities power;
            uint power_status = CallNtPowerInformation(4, IntPtr.Zero, 0, out power,
                (uint)Marshal.SizeOf(typeof(power_capabilities)));
            if (power_status != 0)
            {
                throw new ExternalException("hardware.CallNtPowerInformation(SystemPowerCapabilities) failed: NTSTATUS 0x" +
                    power_status.ToString("X8"), unchecked((int)power_status));
            }

            hardware_snapshot result = new hardware_snapshot();
            result.native_architecture = architecture;
            result.logical_processors = logical_processors;
            result.memory_bytes = checked(installed_kilobytes * 1024UL);
            result.usable_memory_bytes = memory.total_physical;
            result.has_battery = power.batteries_present != 0 && power.batteries_short_term == 0;
            result.modern_standby = power.aoac != 0;
            // Never execute an x64 instruction buffer in an emulated x64 process on ARM64.
            if (architecture == "amd64")
            {
                if (IntPtr.Size != 8)
                {
                    throw new PlatformNotSupportedException("hardware.process_architecture: run 64-bit Windows PowerShell on this amd64 system");
                }
                uint ecx = read_cpuid_leaf_one_ecx();
                bool os_sse42 = IsProcessorFeaturePresent(38);
                bool cpu_sse42 = (ecx & (1U << 20)) != 0;
                if (os_sse42 != cpu_sse42)
                {
                    throw new InvalidOperationException("hardware.sse42_probe: CPUID and Windows feature detection disagree; CPUID=" +
                        cpu_sse42 + ", Windows=" + os_sse42);
                }
                result.sse42 = os_sse42;
                result.popcnt = (ecx & (1U << 23)) != 0;
                result.cpuid_leaf_one_ecx = ecx;
            }
            return result;
        }
    }
}
'@

function Initialize-HardwareProbe {
    if ($null -eq ('onestep_upgrade.hardware_probe' -as [type])) {
        Add-Type -TypeDefinition $script:hardware_probe_source -Language CSharp -ErrorAction Stop
    }
    return $true
}

function Get-HardwareProfile {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw [PlatformNotSupportedException]::new('hardware.platform: native Windows probes require Windows.')
    }
    $null = Initialize-HardwareProbe
    $native = [onestep_upgrade.hardware_probe]::capture()
    $processors = @(Get-CimInstance -ClassName Win32_Processor -OperationTimeoutSec 30 -ErrorAction Stop)
    if ($processors.Count -eq 0) {
        throw [InvalidOperationException]::new('hardware.cim: Win32_Processor returned no processors.')
    }
    $cpu_names = @()
    $physical_cores = 0L
    foreach ($processor in $processors) {
        if ([string]::IsNullOrWhiteSpace([string]$processor.Name) -or $null -eq $processor.NumberOfCores -or [long]$processor.NumberOfCores -lt 1) {
            throw [InvalidOperationException]::new('hardware.cim: processor name or physical-core count is missing or invalid.')
        }
        $cpu_names += ([string]$processor.Name).Trim()
        $physical_cores += [long]$processor.NumberOfCores
    }
    return [pscustomobject]@{
        native_architecture = $native.native_architecture
        cpu_names = [string[]]$cpu_names
        logical_processors = [int]$native.logical_processors
        physical_cores = $physical_cores
        memory_bytes = [long]$native.memory_bytes
        usable_memory_bytes = [long]$native.usable_memory_bytes
        has_battery = $native.has_battery
        modern_standby = $native.modern_standby
        sse42 = $native.sse42
        popcnt = $native.popcnt
        cpuid_leaf_one_ecx = $native.cpuid_leaf_one_ecx
        probe_source = 'GetNativeSystemInfo; GetActiveProcessorCount(all groups); GetPhysicallyInstalledSystemMemory; GlobalMemoryStatusEx; CallNtPowerInformation; CPUID(1).ECX; IsProcessorFeaturePresent(38); Win32_Processor'
    }
}

function Assert-HardwareProfile {
    param([Parameter(Mandatory = $true)]$Hardware)
    foreach ($name in @('native_architecture', 'cpu_names', 'logical_processors', 'physical_cores', 'memory_bytes', 'has_battery', 'modern_standby', 'sse42', 'popcnt')) {
        if ($null -eq $Hardware.PSObject.Properties[$name]) {
            throw [InvalidOperationException]::new("hardware.profile: required probe '$name' is missing.")
        }
    }
    if ($Hardware.native_architecture -ne 'amd64') {
        throw [PlatformNotSupportedException]::new("hardware.architecture: detected '$($Hardware.native_architecture)'; this upgrade uses native amd64 media.")
    }
    foreach ($feature in @('sse42', 'popcnt')) {
        if ($Hardware.$feature -isnot [bool]) {
            throw [InvalidOperationException]::new("hardware.$($feature): instruction support could not be measured.")
        }
        if (!$Hardware.$feature) {
            throw [PlatformNotSupportedException]::new("hardware.$($feature): the CPU does not provide a required Windows 11 instruction set. A model/TPM bypass cannot add instructions.")
        }
    }
    if ($null -eq $Hardware.cpu_names -or @($Hardware.cpu_names).Count -eq 0 -or @($Hardware.cpu_names | Where-Object { [string]::IsNullOrWhiteSpace([string]$_) }).Count -gt 0) {
        throw [InvalidOperationException]::new('hardware.cpu_names: processor identification is missing.')
    }
    foreach ($name in @('logical_processors', 'physical_cores', 'memory_bytes')) {
        if ($null -eq $Hardware.$name -or $Hardware.$name -is [bool] -or $Hardware.$name -is [string] -or $Hardware.$name -is [double] -or $Hardware.$name -is [decimal] -or [long]$Hardware.$name -lt 1) {
            throw [InvalidOperationException]::new("hardware.$($name): the measured value is missing or invalid.")
        }
    }
    if ([long]$Hardware.physical_cores -lt 2 -or [long]$Hardware.logical_processors -lt 2) {
        throw [PlatformNotSupportedException]::new('hardware.processors: at least two physical cores and two logical processors are required.')
    }
    if ([long]$Hardware.memory_bytes -lt 4GB) {
        throw [PlatformNotSupportedException]::new('hardware.memory: at least 4 GiB of physical memory is required; no memory bypass is applied.')
    }
    foreach ($name in @('has_battery', 'modern_standby')) {
        if ($Hardware.$name -isnot [bool]) {
            throw [InvalidOperationException]::new("hardware.$($name): power capability could not be measured.")
        }
    }
    return $Hardware
}

# languages.csv is the one list of Windows 11 media languages; the window reads the same file.
# Names are those of Microsoft's download page and its SKU service.
function Get-LanguageCatalog {
    $rows = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'languages.csv') -Encoding UTF8 -ErrorAction Stop)
    if ($rows.Count -eq 0) { throw [IO.InvalidDataException]::new('language.catalog: languages.csv holds no language.') }
    return $rows
}

function Get-LanguageProfile {
    # Accepts the four-digit LCID or the culture name. Older Windows reports two retired names.
    param([Parameter(Mandatory = $true)][string]$InstallLanguage)
    $requested = $InstallLanguage.Trim()
    $retired = @{ 'zh-HK' = 'zh-TW'; 'sr-Latn-CS' = 'sr-Latn-RS' }
    if ($retired.ContainsKey($requested)) { $requested = $retired[$requested] }
    $rows = @(Get-LanguageCatalog | Where-Object { $_.lcid -ieq $requested -or $_.culture -ieq $requested })
    if ($rows.Count -ne 1) {
        throw [PlatformNotSupportedException]::new("language.install_language: '$InstallLanguage' has no official Windows 11 media; refusing a cross-language upgrade.")
    }
    return [pscustomobject]@{
        install_language = $rows[0].lcid; culture = $rows[0].culture
        fido_language = $rows[0].sku_name; hash_label = $rows[0].hash_label
    }
}

# Setup keeps programs only when the media carries the installed base language, so the media
# language is never the chosen display language. The chosen one is added after the upgrade.
function Get-DisplayLanguagePlan {
    param([Parameter(Mandatory = $true)][string]$BaseCulture, [string]$RequestedCulture = '', [Parameter(Mandatory = $true)][string]$TargetEdition)
    $base = (Get-LanguageProfile $BaseCulture).culture
    if (!$RequestedCulture) { return [pscustomobject]@{ media_culture = $base; display_culture = $base; add_language = $false } }
    $display = (Get-LanguageProfile $RequestedCulture).culture
    if ($display -ne $base -and $TargetEdition -in @('CoreSingleLanguage', 'CoreCountrySpecific')) {
        throw [NotSupportedException]::new("language.single_language_edition: $TargetEdition cannot add a display language.")
    }
    return [pscustomobject]@{ media_culture = $base; display_culture = $display; add_language = ($display -ne $base) }
}

# Workstations is the default target. Keep holds the installed edition.
function Get-TargetEdition {
    param([Parameter(Mandatory = $true)][string]$CurrentEdition, [ValidateSet('workstation', 'keep')][string]$Choice = 'workstation')
    if ($CurrentEdition -notin @('Core', 'CoreSingleLanguage', 'Professional', 'ProfessionalWorkstation')) {
        throw [NotSupportedException]::new("edition.source: $CurrentEdition has no program-keeping route in this tool.")
    }
    if ($Choice -eq 'keep') { return $CurrentEdition }
    return 'ProfessionalWorkstation'
}

function Get-OptimizationPlan {
    param([Parameter(Mandatory = $true)]$Hardware)
    $null = Assert-HardwareProfile -Hardware $Hardware
    # Pro-supported policy mappings: policy-csp-privacy, policy-csp-system, policy-csp-experience.
    # User preferences: https://learn.microsoft.com/windows-server/remote/remote-desktop-services/remote-desktop-services-vdi-optimize-configuration
    # The cited per-user values do not require Enterprise policies. A readback proves the
    # preference was stored, not that every future Windows shell will render it identically.
    $preferences = 'HKCU:/Software/Microsoft/Windows/CurrentVersion/ContentDeliveryManager'
    $items = @(
        [pscustomobject]@{ id = 'disable_advertising_id'; scope = 'machine'; path = 'HKLM:/Software/Policies/Microsoft/Windows/AdvertisingInfo'; name = 'DisabledByGroupPolicy'; kind = 'DWord'; value = 1; reason = 'Disable the advertising identifier through a policy supported by Pro.'; applicability = 'applicable' }
        [pscustomobject]@{ id = 'required_diagnostic_data'; scope = 'machine'; path = 'HKLM:/Software/Policies/Microsoft/Windows/DataCollection'; name = 'AllowTelemetry'; kind = 'DWord'; value = 1; reason = 'Disable optional diagnostic data while retaining the supported Pro minimum and update diagnostics.'; applicability = 'applicable' }
        [pscustomobject]@{ id = 'disable_tailored_experiences'; scope = 'user'; path = 'HKCU:/Software/Policies/Microsoft/Windows/CloudContent'; name = 'DisableTailoredExperiencesWithDiagnosticData'; kind = 'DWord'; value = 1; reason = 'Do not reuse diagnostic data for personalized tips and offers.'; applicability = 'applicable' }
        [pscustomobject]@{ id = 'disable_windows_tips'; scope = 'user'; path = $preferences; name = 'SubscribedContent-338389Enabled'; kind = 'DWord'; value = 0; reason = 'Disable the documented per-user tips subscription without suppressing application or security notifications.'; applicability = 'applicable' }
        [pscustomobject]@{ id = 'disable_settings_suggestions'; scope = 'user'; path = $preferences; name = 'SubscribedContent-338393Enabled'; kind = 'DWord'; value = 0; reason = 'Disable the documented Settings suggestion subscription.'; applicability = 'applicable' }
        [pscustomobject]@{ id = 'disable_settings_suggestions_primary'; scope = 'user'; path = $preferences; name = 'SubscribedContent-353694Enabled'; kind = 'DWord'; value = 0; reason = 'Disable the additional Settings suggestion subscription documented by Microsoft.'; applicability = 'applicable' }
        [pscustomobject]@{ id = 'disable_settings_suggestions_secondary'; scope = 'user'; path = $preferences; name = 'SubscribedContent-353696Enabled'; kind = 'DWord'; value = 0; reason = 'Disable the remaining documented Settings suggestion subscription.'; applicability = 'applicable' }
    )
    $constrained = [long]$Hardware.memory_bytes -lt 8GB -or [long]$Hardware.physical_cores -le 2
    $animation_reason = 'Preserve existing animations on this hardware; no measured performance improvement is claimed.'
    $animation_applicability = 'not_applicable'
    if ($constrained) {
        $animation_reason = 'Reduce minimize/maximize animation work on a device with under 8 GiB RAM or at most two physical cores; effective after the next sign-in.'
        $animation_applicability = 'applicable'
    }
    $items += [pscustomobject]@{ id = 'reduce_window_animations'; scope = 'user'; path = 'HKCU:/Control Panel/Desktop/WindowMetrics'; name = 'MinAnimate'; kind = 'String'; value = '0'; reason = $animation_reason; applicability = $animation_applicability }
    # Power, pagefile, security, services, virtualization and existing cloud settings are
    # intentionally absent. Preserve OEM/Modern Standby power policy and automatic pagefile behavior.
    return $items
}
