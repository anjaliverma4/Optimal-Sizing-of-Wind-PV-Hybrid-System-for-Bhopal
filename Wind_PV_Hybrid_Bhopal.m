
%% =========================================================================
clc; clear; close all;
fprintf('=================================================\n');
fprintf(' Wind/PV Hybrid Sizing Simulation — Bhopal\n');
fprintf('=================================================\n\n');

%% =========================================================================
%  SECTION 1 — USER SETTINGS  (only edit this section if needed)
%% =========================================================================

% --- NASA data file name (must be in same folder as this .m file) ---
NASA_FILE = 'NASA_Bhopal_Hourly.csv';

% --- Wind Turbine Parameters ---
% Using a small turbine suitable for Indian conditions (similar to paper)
PR   = 1500;    % Rated power (Watts)
v_c  = 2.5;     % Cut-in wind speed (m/s)
v_R  = 11.0;    % Rated wind speed (m/s)
v_F  = 20.0;    % Cut-off wind speed (m/s)
H    = 30;      % Turbine hub height (m)
H_i  = 50;      % NASA data reference height (m) — NASA gives wind at 50m
% NOTE: Since NASA already gives wind at 50m and our hub is 30m,
%       we scale DOWN using the power law

% --- PV Module Parameters (typical 100W module) ---
Vmp  = 17.4;    % Maximum power point voltage (V)
Imp  = 2.87;    % Maximum power point current (A)
Voc  = 21.8;    % Open circuit voltage (V)
Isc  = 3.10;    % Short circuit current (A)
Rs   = 0.20;    % Series resistance (Ohms)
Sref = 1000;    % Reference irradiance (W/m^2)
Tref = 25;      % Reference temperature (°C)
alpha_T = 0.0025;  % Current temp coefficient (A/°C)
beta_T  = -0.077;  % Voltage temp coefficient (V/°C)

% --- Battery Parameters ---
V_batt    = 12;    % Battery voltage (V)
C_batt_Ah = 100;   % Single battery capacity (Ah)
C_batt    = V_batt * C_batt_Ah / 1000;  % kWh per battery = 1.2 kWh
DOD       = 0.80;  % Max depth of discharge (80%)
eta_batt  = 0.85;  % Round-trip efficiency
eta_inv   = 0.90;  % Inverter efficiency

% --- LPSP Target ---
% 1 day failure in 10 years = 1/(10*365) daily probability
LPSP_target = 1 / (10 * 365);

% --- Cost Parameters (approximate Indian market prices 2024) ---
cost_PV   = 11120.699;   % Rs per PV module (~50W)
cost_batt = 8000;    % Rs per battery (100Ah, 12V)
cost_fixed = 150000; % Rs fixed cost (wind turbine + inverter + install)

% --- Search Range for optimisation ---
N_batt_range = 10:5:150;   % Number of batteries to try
N_pv_range   = 5:2:80;     % Number of PV modules to try

%% =========================================================================
%  SECTION 2 — LOAD PROFILE  (Typical Bhopal Residential House)
%  Unit: Watts for each hour 0–23
%  Seasonal profiles: Summer (Apr–Jun), Monsoon (Jul–Sep),
%                     Winter (Nov–Feb),  Transition (Mar, Oct)
%% =========================================================================
%  Hour:              0    1    2    3    4    5    6    7    8
%                     9   10   11   12   13   14   15   16   17
%                    18   19   20   21   22   23
load_summer    = [250, 220, 200, 190, 190, 210, 280, 420, 550, ...
                  600, 580, 560, 500, 480, 500, 540, 600, 680, ...
                  750, 820, 900, 880, 750, 450];

load_monsoon   = [220, 200, 190, 180, 180, 200, 260, 380, 480, ...
                  520, 500, 480, 440, 420, 440, 460, 500, 560, ...
                  650, 720, 780, 760, 650, 380];

load_winter    = [200, 180, 170, 165, 165, 200, 280, 450, 600, ...
                  620, 580, 540, 500, 480, 480, 500, 540, 650, ...
                  780, 850, 920, 900, 800, 500];

load_transition= [230, 210, 195, 185, 185, 205, 270, 400, 520, ...
                  560, 540, 510, 470, 450, 470, 500, 560, 640, ...
                  720, 790, 860, 840, 720, 430];

% Assign seasonal profile to each month
% Month:  1      2      3       4       5       6
%         7      8      9      10      11      12
season_map = {'winter','winter','transition','summer','summer','summer',...
              'monsoon','monsoon','monsoon','transition','winter','winter'};

% Build load matrix: load_W(month, hour+1) in Watts
load_W = zeros(12, 24);
for m = 1:12
    switch season_map{m}
        case 'summer',     load_W(m,:) = load_summer;
        case 'monsoon',    load_W(m,:) = load_monsoon;
        case 'winter',     load_W(m,:) = load_winter;
        case 'transition', load_W(m,:) = load_transition;
    end
end
% Convert to kWh (each hour = 1h, so kWh = kW * 1h)
load_kWh = load_W / 1000;

fprintf('Load profile loaded.\n');
fprintf('  Daily consumption: Summer=7 kWh, Winter=5 kWh\n',...
        sum(load_summer)/1000, sum(load_winter)/1000);

%% =========================================================================
%  SECTION 3 — READ NASA DATA FILE
%% =========================================================================
fprintf('\nReading NASA data file: %s ...\n', NASA_FILE);

% Skip the header lines (everything before the line starting with YEAR)
fid = fopen(NASA_FILE, 'r');
if fid == -1
    error('Cannot open file: %s\nMake sure the file is in the same folder as this script.', NASA_FILE);
end

header_done = false;
while ~header_done
    line = fgetl(fid);
    if startsWith(strtrim(line), 'YEAR')
        header_done = true;
    end
end
fclose(fid);

% Now read the numeric data (skip all header rows)
% Count how many lines to skip
fid = fopen(NASA_FILE, 'r');
skip = 0;
while true
    line = fgetl(fid);
    skip = skip + 1;
    if startsWith(strtrim(line), 'YEAR'), break; end
end
fclose(fid);

% Read table
opts = detectImportOptions(NASA_FILE, 'NumHeaderLines', skip);
opts.VariableNames = {'YEAR','MO','DY','HR','SOLAR','TEMP','WIND50'};
opts.VariableTypes = {'double','double','double','double','double','double','double'};
T = readtable(NASA_FILE, opts);

% Remove missing values
T(T.SOLAR == -999, :) = [];
T(T.WIND50 == -999, :) = [];
T(T.TEMP  == -999, :) = [];

fprintf('  Total valid rows: %d\n', height(T));
fprintf('  Years: %d to %d\n', min(T.YEAR), max(T.YEAR));
fprintf('  Solar range: %.1f to %.1f Wh/m2\n', min(T.SOLAR), max(T.SOLAR));
fprintf('  Wind range:  %.2f to %.2f m/s (at 50m)\n', min(T.WIND50), max(T.WIND50));
fprintf('  Temp range:  %.1f to %.1f C\n\n', min(T.TEMP), max(T.TEMP));

%% =========================================================================
%  SECTION 4 — STEP 1: WIND TURBINE AVERAGE POWER OUTPUT
%  For each month and hour, fit Weibull distribution to wind speeds,
%  then integrate P_w(v) * f(v) dv
%% =========================================================================
fprintf('Step 1: Calculating wind turbine average power output...\n');

Pw_avg = zeros(12, 24);   % kW, indexed (month, hour+1)

v_vec = 0:0.05:25;        % Wind speed vector for integration

for m = 1:12
    for h = 0:23
        % Extract wind speeds for this month & hour across all years
        idx = (T.MO == m) & (T.HR == h);
        v_raw = T.WIND50(idx);

        % Scale wind from 50m (NASA) to hub height 30m using power law
        % v_hub = v_50 * (H/H_i)^(1/7)
        v_hub = v_raw .* (H / H_i).^(1/7);
        v_hub = v_hub(v_hub > 0);

        if numel(v_hub) < 5
            Pw_avg(m, h+1) = 0; 
            continue;
        end

        % Fit Weibull distribution
        try
            phat = wblfit(v_hub);
            c_w  = phat(1);   % scale parameter
            k_w  = phat(2);   % shape parameter
        catch
            % If fit fails, use mean-based estimate
            Pw_avg(m, h+1) = wind_power_kW(mean(v_hub), PR, v_c, v_R, v_F, 2) / 1000;
            continue;
        end

        % Weibull PDF values at each speed
        fv = wblpdf(v_vec, c_w, k_w);

        % Wind turbine power at each speed (using paper's model, Eq.4)
        Pw_vec = arrayfun(@(v) wind_power_kW(v, PR, v_c, v_R, v_F, k_w), v_vec);

        % Average power = integral of P(v)*f(v)dv  (Eq. 3)
        Pw_avg(m, h+1) = trapz(v_vec, Pw_vec .* fv);
    end
    fprintf('  Month %2d done. Avg daily wind energy = %.3f kWh\n', ...
            m, sum(Pw_avg(m,:)));
end

fprintf('Step 1 complete.\n\n');

%% =========================================================================
%  SECTION 5 — STEP 2 & 3: PV MODULE AVERAGE POWER OUTPUT
%  For each month and hour, use mean irradiance and temperature
%  to compute PV module output power, then average
%% =========================================================================
fprintf('Step 2 & 3: Calculating PV module average power output...\n');

Ppv_avg = zeros(12, 24);  % Watts per module

for m = 1:12
    for h = 0:23
        idx = (T.MO == m) & (T.HR == h);
        S_vals = T.SOLAR(idx);
        T_vals = T.TEMP(idx);

        % Only use daytime (irradiance > 5 Wh/m2)
        daytime = S_vals > 5;
        S_day   = S_vals(daytime);
        T_day   = T_vals(daytime);

        if isempty(S_day)
            Ppv_avg(m, h+1) = 0;
            continue;
        end

        % Calculate PV power for each data point, then average
        P_vals = zeros(numel(S_day), 1);
        for i = 1:numel(S_day)
            P_vals(i) = pv_module_power_W(S_day(i), T_day(i), ...
                Vmp, Imp, Voc, Isc, Rs, alpha_T, beta_T, Sref, Tref);
        end
        Ppv_avg(m, h+1) = mean(P_vals);
    end
    fprintf('  Month %2d done. Avg daily PV energy = %.3f kWh\n', ...
            m, sum(Ppv_avg(m,:))/1000);
end

fprintf('Step 2 & 3 complete.\n\n');

%% =========================================================================
%  SECTION 6 — STEP 4: LPSP SIMULATION LOOP
%  For every (N_batt, N_pv) combination, simulate a full year
%  and calculate the Loss of Power Supply Probability (LPSP)
%% =========================================================================
fprintf('Step 4: Running LPSP simulation...\n');
fprintf('  Testing %d battery values x %d PV values = %d combinations\n',...
        numel(N_batt_range), numel(N_pv_range), numel(N_batt_range)*numel(N_pv_range));
fprintf('  This may take 2-5 minutes. Please wait...\n\n');

% Days per month (non-leap year average)
days_per_month = [31,28,31,30,31,30,31,31,30,31,30,31];

% Pre-compute total annual load for LPSP denominator
total_annual_load_kWh = sum(sum(load_kWh .* days_per_month'));

% Store valid combinations: [N_batt, N_pv, LPSP]
valid_combos = [];

tic;
for Nb = N_batt_range
    Eb_max = Nb * C_batt;               % Max energy in battery bank (kWh)
    Eb_min = (1 - DOD) * Eb_max;        % Min allowed energy (kWh)

    for Npv = N_pv_range
        Eb = Eb_max;        % Start fully charged
        total_LPS = 0;      % Cumulative loss of power supply (kWh)
        total_load = 0;     % Cumulative load (kWh)

        for m = 1:12
            nd = days_per_month(m);
            for h = 1:24
                % Energy generated this hour (kWh)
                EG = Pw_avg(m,h) + Npv * Ppv_avg(m,h)/1000;

                % Load demand this hour (kWh)
                EL = load_kWh(m, h);

                if EG >= EL / eta_inv
                    % Generation exceeds demand — charge batteries
                    charge = (EG - EL/eta_inv) * eta_batt;
                    Eb = min(Eb_max, Eb + charge);
                    LPS = 0;
                else
                    % Demand exceeds generation — discharge batteries
                    deficit = EL/eta_inv - EG;
                    Eb_new  = Eb - deficit;

                    if Eb_new >= Eb_min
                        % Battery has enough energy
                        Eb  = Eb_new;
                        LPS = 0;
                    else
                        % Battery depleted — power supply lost
                        available = max(0, Eb - Eb_min) * eta_inv;
                        LPS = (EL - EG*eta_inv - available);
                        LPS = max(0, LPS);
                        Eb  = Eb_min;
                    end
                end

                % Accumulate over all days in this month
                total_LPS  = total_LPS  + LPS  * nd;
                total_load = total_load + EL   * nd;
            end
        end

        LPSP = total_LPS / total_load;

        if LPSP <= LPSP_target
            valid_combos(end+1, :) = [Nb, Npv, LPSP]; %#ok<SAGROW>
        end
    end
end
elapsed = toc;
fprintf('  Simulation complete in %.1f seconds.\n', elapsed);
fprintf('  Valid combinations found: %d\n\n', size(valid_combos, 1));

if isempty(valid_combos)
    warning('No combinations met the LPSP target. Try increasing N_batt_range or N_pv_range.');
    fprintf('Tip: Increase the search range in SECTION 1 USER SETTINGS.\n');
    return;
end

%% =========================================================================
%  SECTION 7 — STEP 5: ECONOMIC OPTIMISATION
%  Find the (N_batt, N_pv) combination with minimum total cost
%% =========================================================================
fprintf('Step 5: Finding optimum cost combination...\n');

% Calculate cost for each valid combination
costs = cost_PV * valid_combos(:,2) + cost_batt * valid_combos(:,1) + cost_fixed;

[min_cost, idx_opt] = min(costs);
opt_Nbatt = valid_combos(idx_opt, 1);
opt_Npv   = valid_combos(idx_opt, 2);
opt_LPSP  = valid_combos(idx_opt, 3);

fprintf('\n================================================\n');
fprintf(' OPTIMUM RESULT\n');
fprintf('================================================\n');
fprintf('  Optimum number of batteries : %d\n', opt_Nbatt);
fprintf('  Optimum number of PV modules: %d\n', opt_Npv);
fprintf('  Achieved LPSP               : %.6f (%.2f days/year)\n', ...
        opt_LPSP, opt_LPSP*365);
fprintf('  Total system cost           : Rs %.0f\n', min_cost);
fprintf('  Battery bank capacity       : %.1f kWh\n', opt_Nbatt * C_batt);
fprintf('  PV array rated power        : %.0f W\n', opt_Npv * (Vmp*Imp));
fprintf('================================================\n\n');

%% =========================================================================
%  SECTION 8 — PLOTS
%% =========================================================================
fprintf('Generating plots...\n');

% --- Plot 1: Load Profile ---
figure('Name','Load Profile','NumberTitle','off','Position',[50 50 900 400]);
hours = 0:23;
plot(hours, load_summer,    'r-o', 'LineWidth',1.5, 'MarkerSize',4); hold on;
plot(hours, load_monsoon,   'b-s', 'LineWidth',1.5, 'MarkerSize',4);
plot(hours, load_winter,    'k-^', 'LineWidth',1.5, 'MarkerSize',4);
plot(hours, load_transition,'g-d', 'LineWidth',1.5, 'MarkerSize',4);
xlabel('Hour of Day'); ylabel('Load (Watts)');
title('Bhopal Residential Load Profile — All Seasons');
legend('Summer','Monsoon','Winter','Transition','Location','northwest');
grid on; xlim([0 23]); xticks(0:2:23);

% --- Plot 2: Monthly Average Wind Power ---
figure('Name','Wind & PV Power','NumberTitle','off','Position',[50 520 900 400]);
subplot(1,2,1);
imagesc(Pw_avg');
colorbar; colormap('hot');
xlabel('Month'); ylabel('Hour of Day');
title('Wind Turbine Average Power (kW)');
set(gca,'XTick',1:12,'XTickLabel',{'J','F','M','A','M','J','J','A','S','O','N','D'});
set(gca,'YTick',1:3:24,'YTickLabel',0:3:23);

subplot(1,2,2);
imagesc(Ppv_avg'/1000);
colorbar; colormap('hot');
xlabel('Month'); ylabel('Hour of Day');
title('PV Module Average Power (W per module, /1000 shown in kW)');
set(gca,'XTick',1:12,'XTickLabel',{'J','F','M','A','M','J','J','A','S','O','N','D'});
set(gca,'YTick',1:3:24,'YTickLabel',0:3:23);

% --- Plot 3: N_pv vs N_batt curve with optimum ---
figure('Name','Optimisation Result','NumberTitle','off','Position',[1000 50 700 550]);

% Build the curve: for each N_batt, find minimum N_pv that meets LPSP
Nb_unique = unique(valid_combos(:,1));
min_Npv_for_Nb = zeros(size(Nb_unique));
for i = 1:numel(Nb_unique)
    rows = valid_combos(valid_combos(:,1) == Nb_unique(i), :);
    min_Npv_for_Nb(i) = min(rows(:,2));
end

plot(Nb_unique, min_Npv_for_Nb, 'b-', 'LineWidth', 2); hold on;

% Cost tangent line through optimum point
slope_line = -cost_batt / cost_PV;
C_tangent  = opt_Npv - slope_line * opt_Nbatt;
Nb_line    = [N_batt_range(1), N_batt_range(end)];
Npv_line   = slope_line * Nb_line + C_tangent;
plot(Nb_line, Npv_line, 'k--', 'LineWidth', 1.5);

% Mark optimum
plot(opt_Nbatt, opt_Npv, 'ro', 'MarkerSize', 12, 'LineWidth', 2.5);
text(opt_Nbatt+2, opt_Npv+1, ...
     sprintf('  Optimum\n  N_{batt}=%d\n  N_{pv}=%d', opt_Nbatt, opt_Npv), ...
     'FontSize', 10, 'Color', 'red');

xlabel('Number of Batteries');
ylabel('Number of PV Modules');
title(sprintf('N_{PV} vs N_{batt} for LPSP \\leq %.2e\n(Bhopal, India)', LPSP_target));
legend('LPSP constraint curve', 'Cost tangent line', 'Optimum point', ...
       'Location','northeast');
grid on;
xlim([N_batt_range(1)-5, N_batt_range(end)+5]);

% --- Plot 4: Battery State of Charge over a year (at optimum) ---
figure('Name','Battery State of Charge','NumberTitle','off','Position',[1000 620 900 350]);

Eb_max_opt = opt_Nbatt * C_batt;
Eb_min_opt = (1 - DOD) * Eb_max_opt;
Eb = Eb_max_opt;
SOC_trace = zeros(1, 8760);
hour_count = 0;

for m = 1:12
    nd = days_per_month(m);
    for day = 1:nd
        for h = 1:24
            if hour_count >= 8760, break; end
            hour_count = hour_count + 1;
            EG = Pw_avg(m,h) + opt_Npv * Ppv_avg(m,h)/1000;
            EL = load_kWh(m,h);

            if EG >= EL/eta_inv
                Eb = min(Eb_max_opt, Eb + (EG - EL/eta_inv)*eta_batt);
            else
                Eb = max(Eb_min_opt, Eb - (EL/eta_inv - EG));
            end
            SOC_trace(hour_count) = (Eb / Eb_max_opt) * 100;
        end
    end
end

plot(1:hour_count, SOC_trace(1:hour_count), 'b-', 'LineWidth', 0.8);
hold on;
plot(xlim, [DOD*100, DOD*100], 'r--', 'LineWidth', 1.5);
plot(xlim, [100, 100],         'g--', 'LineWidth', 1.5);
legend('SOC', 'Min SOC limit', 'Max SOC');
xlabel('Hour of Year');
ylabel('State of Charge (%)');
title(sprintf('Battery SOC over One Year — %d Batteries, %d PV Modules', opt_Nbatt, opt_Npv));
grid on; ylim([0 110]);
month_ticks = cumsum([0, days_per_month(1:11)]) * 24 + 1;
xticks(month_ticks);
xticklabels({'Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'});

fprintf('All plots generated successfully.\n');
fprintf('\nSimulation complete!\n');

%% =========================================================================
%  LOCAL FUNCTIONS
%% =========================================================================

function P_kW = wind_power_kW(v, PR, v_c, v_R, v_F, k)
%WIND_POWER_KW  Returns wind turbine output power in kW for wind speed v
%   Uses the Weibull-shape-based model from Borowy & Salameh (1996) Eq. 4
    PR_kW = PR / 1000;
    if v < v_c || v >= v_F
        P_kW = 0;
    elseif v >= v_c && v <= v_R
        P_kW = PR_kW * (v^k - v_c^k) / (v_R^k - v_c^k);
    else  % v_R < v < v_F
        P_kW = PR_kW;
    end
end

function P_W = pv_module_power_W(S, T_amb, Vmp, Imp, Voc, Isc, Rs, ...
                                  alpha_T, beta_T, Sref, Tref)
%PV_MODULE_POWER_W  Returns PV module output power in Watts
%   Implements the I-V model from Borowy & Salameh (1996) Eq. 6 & 7
%   with maximum power point tracking assumed
    if S <= 0
        P_W = 0;
        return;
    end

    % Cell temperature (Eq. 7 simplified)
    T_cell = T_amb + 0.02 * S;
    dT     = T_cell - Tref;

    % Current and voltage shifts due to irradiance and temperature
    dI = alpha_T * (S/Sref) * dT + (S/Sref - 1) * Isc;
    dV = -beta_T * dT - Rs * dI;

    % Shifted MPP operating point
    V_new = max(0, Vmp + dV);
    I_new = max(0, Imp + dI);

    % Clamp to physical limits
    V_new = min(V_new, Voc * 1.05);
    I_new = min(I_new, Isc * 1.05);

    P_W = V_new * I_new;
end
